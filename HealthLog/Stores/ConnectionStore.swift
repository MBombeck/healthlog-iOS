import Foundation
import Observation

/// One connection as its page shows it: the state and what can be done about
/// it (#286). The same object for every ``ConnectionProvider``.
///
/// **No persistence.** The state is the server's and is read again after
/// every change. Keys and secrets pass through as arguments and are never
/// kept here; what is typed besides them waits in ``draft``, in memory only.
///
/// **An answer belongs to the account that asked.** A sign-out clears the
/// store and moves ``session`` on; an answer still on its way then is dropped,
/// so the next account never sees the previous one's connection.
@MainActor
@Observable
public final class ConnectionStore {
    public let provider: ConnectionProvider

    public private(set) var status: ConnectionStatus?
    public private(set) var isWorking = false
    public private(set) var error: HLError?
    /// The last live test. `nil` until one ran.
    public private(set) var lastTestResult: ConnectionTestResult?
    /// What the last "Sync now" ended in. Apart from ``error``: "you just
    /// did" and "the provider did not answer" are not failures of this app.
    /// A failure stands in ``error`` alone, so it is said once.
    public private(set) var syncState: ManualSyncState = .idle
    /// Dawarich: the places to choose the home place from; `nil` until read.
    public private(set) var places: [ConnectionPlace]?
    /// Dawarich: the home place chosen here. The server only says that one is
    /// chosen, not which. The id belongs to the connected instance and goes
    /// with it.
    public private(set) var chosenHomeID: Int?
    /// What the forms hold that is no secret. Here and not in the view: the
    /// app lock takes the page down after half a minute in the background, and
    /// the key is fetched in the browser meanwhile.
    public var draft = ConnectionDraft()
    /// The sign-in window was closed and the connection still waits for one.
    public private(set) var signInLeftNothing = false

    /// The Fitbit turndown (`retirement`, or a `410` from a Fitbit route).
    /// Always `nil` for the other providers.
    public private(set) var retirement: FitbitRetirement?
    /// Whether the consolidated status still lists a Fitbit entry. `nil` until
    /// read and after a failed read; `false` from server 1.48.0 on.
    public private(set) var fitbitListed: Bool?
    /// `fitbitRemovalNotice` as the server sent it (server 1.48.0).
    public private(set) var showsRemovalNotice = false

    private let repo: ConnectionRepository
    private let openSignIn: @MainActor (URL) async -> Void
    @ObservationIgnored private var session = 0
    /// Counts the connections: a new one, a removed one and a sign-out each
    /// end what was read for the one before.
    @ObservationIgnored private var connection = 0

    /// `openSignIn` shows a page in a browser window over the app and returns
    /// once the person closed it.
    public init(repo: ConnectionRepository, openSignIn: @escaping @MainActor (URL) async -> Void = { _ in }) {
        self.repo = repo
        self.openSignIn = openSignIn
        provider = repo.provider
    }

    // MARK: - State

    /// `nil` until the first read, so no row flashes a false "Connected".
    public var isConnected: Bool? {
        status.map(\.connected)
    }

    public var stage: ConnectionStage {
        ConnectionStage(provider: provider, status: status, isRetired: isRetired)
    }

    /// Whether the person has an app of their own stored for this provider.
    public var hasOwnApp: Bool {
        status?.hasOwnApp(with: provider) ?? false
    }

    /// The one thing to do about the connection, or `nil`. The server says
    /// "resume" for every paused source but has the route for a few; for the
    /// others connecting again lifts the pause, so that is the step.
    public var nextStep: ConnectionHealth.Action? {
        guard let status, status.connected, !isRetired, let action = status.health?.action else { return nil }
        return action == .resume && provider.resumePath == nil ? .reconnect : action
    }

    /// Whether the step is entering the details again: the connection asks for
    /// a new start, or the key ends within days.
    public var needsNewDetails: Bool {
        guard !provider.usesSignIn, isConnected == true else { return false }
        return nextStep == .reconnect || status?.keyExpiry?.needsNewKey == true
    }

    /// Whether the step is the provider's sign-in.
    public var needsSignIn: Bool {
        stage == .signIn || (provider.usesSignIn && nextStep == .reconnect)
    }

    public func loadStatus() async {
        let started = session
        error = nil
        do {
            let read = try await repo.status()
            guard session == started else { return }
            status = read
            // Also when the web chose another instance meanwhile.
            if read.homePlaceSet == false { chosenHomeID = nil }
        } catch {
            guard session == started else { return }
            report(error)
        }
        await loadRetirement(startedIn: started)
    }

    // MARK: - Changes

    /// Runs one change and reads the state again. Whether the server took the
    /// change: a failed read after it stands on ``error`` but does not undo
    /// it. `false` as well once the person signed out.
    private func change(_ work: () async throws -> Void) async -> Bool {
        let started = session
        isWorking = true
        error = nil
        signInLeftNothing = false
        do {
            try await work()
            guard session == started else { return false }
            await loadStatus()
        } catch {
            guard session == started else { return false }
            report(error)
            isWorking = false
            return false
        }
        guard session == started else { return false }
        isWorking = false
        return true
    }

    /// A cancelled read is the person leaving the page, not a failure.
    private func report(_ failure: any Error) {
        if absorbRetirement(failure) { return }
        let typed = (failure as? HLError) ?? .unknown(String(describing: failure))
        if case .canceled = typed { return }
        if failure is CancellationError { return }
        error = typed
    }

    /// Opens the provider's sign-in and reads the state once the window is
    /// closed, so the page is right without a pull.
    public func signIn(baseURL: URL?) async {
        // Needs a real server and the provider: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        guard let baseURL, let page = provider.signInPage(on: baseURL) else { return }
        guard await change({ await openSignIn(page) }), error == nil else { return }
        // A permission left out on purpose also asks for a sign-in; that one
        // did arrive.
        signInLeftNothing = needsSignIn && (stage == .signIn || status?.health?.state == .actionRequired)
    }

    /// Connects with an address and a key, or replaces them. Nothing known
    /// about the old connection holds for the new one, which may be another
    /// instance.
    public func connect(_ details: ConnectionDetails) async -> Bool {
        guard !DemoNotice.intercept() else { return false }
        guard await change({ try await repo.connect(details) }) else { return false }
        forgetConnection()
        await loadPlaces()
        return true
    }

    public func disconnect() async {
        if await change({ try await repo.disconnect() }) { forgetConnection() }
    }

    public func resume() async {
        guard provider.resumePath != nil else { return }
        _ = await change { try await repo.resume() }
    }

    public func saveCredentials(clientId: String, clientSecret: String) async -> Bool {
        guard !DemoNotice.intercept() else { return false }
        guard await change({ try await repo.saveCredentials(clientId: clientId, clientSecret: clientSecret) }) else { return false }
        draft = ConnectionDraft()
        return true
    }

    /// Removes the person's own app; the connection made with it ends too.
    public func deleteCredentials() async {
        if await change({ try await repo.deleteCredentials() }) { forgetConnection() }
    }

    /// What was said about a connection that is gone, and what was typed for
    /// the next one.
    private func forgetConnection() {
        connection += 1
        draft = ConnectionDraft()
        signInLeftNothing = false
        lastTestResult = nil
        syncState = .idle
        places = nil
        chosenHomeID = nil
    }

    // MARK: - Fetch and test

    /// Asks the server to fetch now.
    ///
    /// A completed run and the answers that are nobody's fault (too soon,
    /// the provider is silent, one is already running) stand on
    /// ``syncState``, a failure on ``error``, never both. After "too soon" and
    /// "already running" nothing ran; after anything else the state is read
    /// again, because a refused key changes what the page asks for.
    public func syncNow() async {
        let started = session
        isWorking = true
        error = nil
        signInLeftNothing = false
        syncState = .running
        do {
            let result = try await repo.sync()
            guard session == started else { return }
            syncState = .completed(result)
            await loadStatus()
        } catch {
            guard session == started else { return }
            if absorbRetirement(error) {
                syncState = .idle
            } else {
                let answer = ManualSyncState.classify(error)
                syncState = answer ?? .idle
                if answer?.nothingRan != true { await loadStatus() }
                guard session == started else { return }
                if answer == nil { report(error) }
            }
        }
        guard session == started else { return }
        isWorking = false
    }

    /// The live test. A refused key or a silent provider lands on ``error``.
    public func testConnection() async {
        guard !DemoNotice.intercept(), provider.testPath != nil else { return }
        let started = session
        isWorking = true
        error = nil
        lastTestResult = nil
        do {
            let result = try await repo.test()
            guard session == started else { return }
            lastTestResult = result
        } catch {
            guard session == started else { return }
            report(error)
        }
        isWorking = false
    }

    // MARK: - Dawarich: the home place

    /// Reads the places once per connection. Without them the page leaves the
    /// choice out, so a failed read says nothing of its own.
    public func loadPlaces() async {
        guard provider == .dawarich, isConnected == true, places == nil else { return }
        let asked = connection
        let read = try? await repo.places()
        guard connection == asked else { return }
        places = read
    }

    /// Shows the choice at once and then what the server stored. Only a
    /// choice it did not store goes back, and only on the same connection.
    public func saveHome(placeID: Int) async {
        let previous = chosenHomeID
        let asked = connection
        chosenHomeID = placeID
        _ = await change {
            do {
                let stored = try await repo.saveHome(placeID: placeID)
                if connection == asked { chosenHomeID = stored }
            } catch {
                if connection == asked { chosenHomeID = previous }
                throw error
            }
        }
    }

    // MARK: - Fitbit: the turndown

    /// The turndown is a second, best-effort read: a failure keeps what was
    /// known and never shows as the connection's error.
    ///
    /// A server that lists Fitbit without `retirement` (before 1.43.11) gets
    /// the dateless notice: Google turned the API off, whatever the server
    /// knows. A server from 1.48.0 lists no Fitbit at all; it only says
    /// whether the removal note is due.
    private func loadRetirement(startedIn started: Int) async {
        guard provider == .fitbit, let read = try? await repo.fitbitState() else { return }
        guard session == started else { return }
        fitbitListed = read.listed
        showsRemovalNotice = read.removalNotice == true
        guard read.listed else { return }
        guard let announced = read.retirement else {
            if retirement == nil { retirement = .retiredByRefusal }
            return
        }
        if retirement == .retiredByRefusal, !announced.ended { return }
        retirement = announced
    }

    /// Whether the provider can no longer be connected. Always for Fitbit
    /// (the Fitbit Web API is off, whatever the server says).
    public var isRetired: Bool {
        provider == .fitbit || retirement?.ended == true
    }

    /// Whether Integrations lists the provider. Fitbit only while the server
    /// still lists it (before 1.48.0) or the account is still connected, and
    /// not when the server says the row is not offered at all.
    public var isOffered: Bool {
        guard provider == .fitbit else { return true }
        guard retirement?.offered != false else { return false }
        return fitbitListed == true || status?.connected == true
    }

    /// Clears the Fitbit removal note at once and tells the server. The
    /// dismiss is idempotent; when it does not land, the next status read
    /// brings the note back, so a failure needs no line of its own.
    public func dismissRemovalNotice() async {
        guard showsRemovalNotice else { return }
        showsRemovalNotice = false
        try? await repo.dismissFitbitRemovalNotice()
    }

    /// A `410 provider_retired` or `route.retired` is the turndown, not a
    /// failure: the notice explains it, so it replaces the error line.
    private func absorbRetirement(_ error: any Error) -> Bool {
        guard provider == .fitbit, FitbitRetirement.isRetiredRefusal(error) else { return false }
        if retirement?.ended != true { retirement = .retiredByRefusal }
        return true
    }

    // MARK: - Sign-out

    public func clearOnLogout() {
        session += 1
        status = nil
        isWorking = false
        error = nil
        forgetConnection()
        retirement = nil
        fitbitListed = nil
        showsRemovalNotice = false
    }
}

/// The connections of the signed-in account, one ``ConnectionStore`` per
/// provider. One object in the environment for all of them: SwiftUI keys the
/// environment by type, and a type per provider was a file of forwarders that
/// grew with every new one.
@MainActor
@Observable
public final class ConnectionStores {
    private let stores: [ConnectionProvider: ConnectionStore]

    public init(api: APIClientProtocol, openSignIn: @escaping @MainActor (URL) async -> Void = { _ in }) {
        stores = Dictionary(uniqueKeysWithValues: ConnectionProvider.allCases.map { provider in
            (provider, ConnectionStore(repo: ConnectionRepository(api: api, provider: provider), openSignIn: openSignIn))
        })
    }

    public subscript(provider: ConnectionProvider) -> ConnectionStore {
        guard let store = stores[provider] else {
            preconditionFailure("The initialiser makes a store for every provider")
        }
        return store
    }

    public func clearOnLogout() {
        stores.values.forEach { $0.clearOnLogout() }
    }
}
