import Foundation
import Observation

/// The one-time hints this account has closed (server 1.50.0, #203,
/// feature key `account.dismissed-hints`).
///
/// A hint the app shares with the web asks here whether it is closed, and
/// closes itself here. Closing counts at once on this device; the write goes
/// to the server right away and, when it does not arrive (offline, a server
/// error), again with the next read. The list and what still waits are kept
/// per account, so a closed hint stays closed across launches.
///
/// Without the key the store is inert: nothing is closed, nothing is asked.
///
/// **No 422 loop.** Only ids of ``DismissedHint`` exist, which are the
/// server's registry. Should a server still refuse a write (422), the ids of
/// that write are kept as closed on this device and never sent again.
@MainActor
@Observable
final class DismissedHintsStore {
    /// What is kept per account.
    struct Snapshot: Codable, Equatable {
        /// The server's list as last read or answered.
        var server: [String] = []
        /// Closed here, not yet confirmed by the server.
        var dismiss: [String] = []
        /// Brought back here, not yet confirmed by the server.
        var restore: [String] = []
        /// Closed here and refused by the server: never sent again.
        var localOnly: [String] = []
    }

    static let defaultsKeyPrefix = "hl.account.dismissedHints.v1."

    private(set) var snapshot = Snapshot()
    @ObservationIgnored private var loadedFor: String?
    @ObservationIgnored private var isFlushing = false
    @ObservationIgnored private let transport: DismissedHintsTransport
    @ObservationIgnored private let userID: @MainActor () -> String?
    @ObservationIgnored private let isOpen: @MainActor () -> Bool
    @ObservationIgnored private let defaults: UserDefaults

    init(
        transport: DismissedHintsTransport,
        userID: @escaping @MainActor () -> String?,
        isOpen: @escaping @MainActor () -> Bool = { ServerFeatureKeys.isOpen(.accountDismissedHints) },
        defaults: UserDefaults = .standard
    ) {
        self.transport = transport
        self.userID = userID
        self.isOpen = isOpen
        self.defaults = defaults
    }

    /// Whether the server keeps closed hints for this account. A hint offers
    /// its account-wide close only then.
    var isAvailable: Bool {
        isOpen() && userID() != nil
    }

    /// The ids that count as closed on this device right now.
    var effectiveList: [String] {
        let current = currentSnapshot
        return DismissedHints.next(current.server, dismiss: current.dismiss + current.localOnly, restore: current.restore)
    }

    /// A pure read, safe in a view body: it never writes the store's state.
    func isDismissed(_ hint: DismissedHint) -> Bool {
        guard isAvailable else { return false }
        return DismissedHints.isDismissed(hint, in: effectiveList)
    }

    /// The signed-in account's list: the one in memory once adopted, else
    /// the one kept on disk for it.
    private var currentSnapshot: Snapshot {
        guard let id = userID() else { return Snapshot() }
        return loadedFor == id ? snapshot : stored(for: id)
    }

    private func stored(for id: String) -> Snapshot {
        defaults.data(forKey: Self.defaultsKeyPrefix + id)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    /// Closes the hint: at once here, then on the server.
    func dismiss(_ hint: DismissedHint) async {
        guard isAvailable else { return }
        adoptAccount()
        snapshot.restore.removeAll { $0 == hint.id }
        if !DismissedHints.isDismissed(hint, in: snapshot.server), !snapshot.dismiss.contains(hint.id) {
            snapshot.dismiss.append(hint.id)
        }
        persist()
        await flush()
    }

    /// Brings the hint back: at once here, then on the server. Restoring a
    /// family restores its members.
    func restore(_ hint: DismissedHint) async {
        guard isAvailable else { return }
        adoptAccount()
        let covers: (String) -> Bool = { $0 == hint.id || $0.hasPrefix("\(hint.id).") }
        snapshot.dismiss.removeAll(where: covers)
        snapshot.localOnly.removeAll(where: covers)
        if snapshot.server.contains(where: covers), !snapshot.restore.contains(hint.id) {
            snapshot.restore.append(hint.id)
        }
        persist()
        await flush()
    }

    /// Sends what still waits, then reads the account's list. Called when
    /// the app comes forward and when a surface with a shared hint appears.
    func refresh() async {
        guard isAvailable else { return }
        adoptAccount()
        let account = loadedFor
        await flush()
        guard let fresh = try? await transport.list(), account == userID() else { return }
        snapshot.server = fresh
        settleAgainstServer()
        persist()
    }

    /// The leaving account's list goes with it; what it still had to send
    /// stays on disk under its own key and is sent when it signs in again.
    func clearOnLogout() {
        snapshot = Snapshot()
        loadedFor = nil
    }

    // MARK: - Internals

    /// Loads the kept list of the signed-in account once per account.
    private func adoptAccount() {
        guard let id = userID(), loadedFor != id else { return }
        loadedFor = id
        snapshot = stored(for: id)
    }

    private func persist() {
        guard let id = loadedFor, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.defaultsKeyPrefix + id)
    }

    /// One write per round with everything that waits; a write that fails
    /// for a passing reason is left for the next ``refresh()``.
    private func flush() async {
        guard !isFlushing else { return }
        isFlushing = true
        defer { isFlushing = false }
        while !snapshot.dismiss.isEmpty || !snapshot.restore.isEmpty {
            let account = loadedFor
            let dismiss = snapshot.dismiss
            let restore = snapshot.restore
            do {
                let stored = try await transport.change(dismiss: dismiss, restore: restore)
                guard account == userID(), account == loadedFor else { return }
                snapshot.server = stored
                snapshot.dismiss.removeAll(where: dismiss.contains)
                snapshot.restore.removeAll(where: restore.contains)
                persist()
            } catch let error as HLError where Self.isRefusedForGood(error) {
                guard account == loadedFor else { return }
                // Refused for good: closed here, never sent again.
                snapshot.localOnly.append(contentsOf: dismiss.filter { !snapshot.localOnly.contains($0) })
                snapshot.dismiss.removeAll(where: dismiss.contains)
                snapshot.restore.removeAll(where: restore.contains)
                persist()
            } catch {
                return
            }
        }
    }

    /// A write the server will refuse again however often it is sent (422
    /// for an id it does not know, 400, 413, 415). Everything else, offline
    /// and server errors included, is repeated.
    nonisolated static func isRefusedForGood(_ error: HLError) -> Bool {
        switch error {
        case let .server(status, _, _): [400, 413, 415, 422].contains(status)
        case .refusedWithReason: true
        default: false
        }
    }

    /// After a read: what the server already holds no longer waits.
    private func settleAgainstServer() {
        snapshot.dismiss.removeAll { snapshot.server.contains($0) }
        snapshot.restore.removeAll { id in
            !snapshot.server.contains { $0 == id || $0.hasPrefix("\(id).") }
        }
    }
}
