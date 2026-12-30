import SwiftUI

/// The page of one connection, the same for every ``ConnectionProvider``
/// (#286): the state with the one thing to do about it, "Disconnect" at
/// the end, and under "Advanced" what only a few need.
///
/// What stands here follows from the server's answer (``ConnectionStage``)
/// and from the provider's row in the table. There is no branch for a single
/// provider except the home place, which only Dawarich has.
struct ConnectionScreen: View {
    let provider: ConnectionProvider

    @Environment(\.appContainer) private var container
    @Environment(ConnectionStores.self) private var stores
    @Environment(AuthStore.self) private var auth
    @Environment(SettingsStore.self) private var settings
    /// `nil`: closed, unless new details are needed or some are half typed.
    @State private var showsAdvanced: Bool?
    /// The last failure came from the form under "Advanced" and stands there.
    @State private var failedBelow = false
    @State private var refreshTick = 0

    private var store: ConnectionStore {
        stores[provider]
    }

    var body: some View {
        HLPage {
            statusCard
            if store.stage == .connected, let places = store.places, !places.isEmpty {
                ConnectionHomeCard(store: store, places: places)
            }
            if hasAdvanced {
                advanced
            }
        }
        .navigationTitle(Text(verbatim: provider.displayName))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .hlRefresh(in: .scrollView) {
            await load()
            refreshTick &+= 1
        }
        .sensoryFeedback(.success, trigger: refreshTick)
        // Every new attempt starts without an error.
        .onChange(of: store.error == nil) { _, isClear in
            if isClear { failedBelow = false }
        }
        // Open even when it was closed by hand before.
        .onChange(of: store.needsNewDetails) { _, isNeeded in
            if isNeeded { showsAdvanced = nil }
        }
    }

    private func load() async {
        await store.loadStatus()
        await store.loadPlaces()
    }

    // MARK: - State

    private var statusCard: some View {
        HLCard(
            // The page is named after the provider; the card says its state.
            "Status",
            footer: footer,
            trailing: { ConnectionPill(store: store) },
            content: {
                VStack(alignment: .leading, spacing: HLSpace.md) {
                    stageContent
                    if store.signInLeftNothing {
                        Text("connection.signIn.nothing \(provider.displayName)")
                            .hlText(.rowSubtitle)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("connection.signIn.nothing")
                    }
                    if !failedBelow { failure }
                }
            }
        )
    }

    @ViewBuilder
    private var failure: some View {
        if let error = store.error {
            HLFormErrorText(ConnectionErrorText.sentence(for: error, provider: provider))
                .accessibilityIdentifier("connection.error")
        }
    }

    /// One sentence, only while there is something to enter or to sign in to.
    private var footer: LocalizedStringKey? {
        switch store.stage {
        case .needsOwnApp, .details: "connection.form.footer"
        case .signIn: signInFooter
        case .connected: store.needsSignIn ? signInFooter : nil
        case .loading, .retired: nil
        }
    }

    /// The browser may be signed in to another account, and the server connects
    /// that one. So the sentence names the account of this app.
    private var signInFooter: LocalizedStringKey {
        if let account = Self.accountName(profile: settings.profile, user: signedInUser) {
            "connection.signIn.footer.account \(provider.displayName) \(account)"
        } else {
            "connection.signIn.footer \(provider.displayName)"
        }
    }

    private var signedInUser: User? {
        guard case let .authenticated(user) = auth.phase else { return nil }
        return user
    }

    /// What a person signs in with: the user name, else the email address. Not
    /// the display name, two accounts can share it.
    nonisolated static func accountName(profile: UserProfile?, user: User?) -> String? {
        [profile?.username, user?.username, profile?.email, user?.email]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    @ViewBuilder
    private var stageContent: some View {
        switch store.stage {
        case .loading:
            EmptyView()
        case .retired:
            retired
        case .connected:
            connected
        case .needsOwnApp:
            ConnectionAppForm(store: store) { finished($0) }
        case .signIn:
            signInButton
        case .details:
            ConnectionDetailsForm(store: store, saves: "Connect") { finished($0) }
        }
    }

    private func finished(_ succeeded: Bool) {
        if succeeded { refreshTick &+= 1 }
    }

    private func finishedBelow(_ succeeded: Bool) {
        failedBelow = !succeeded && store.error != nil
        if succeeded { showsAdvanced = nil }
        finished(succeeded)
    }

    private var signInButton: some View {
        HLButton(
            Text(verbatim: String(format: String(localized: "integration.connectProvider"), provider.displayName)),
            systemImage: "link",
            variant: .primary,
            width: .fitted,
            isLoading: store.isWorking
        ) {
            Task { await signIn() }
        }
        .accessibilityIdentifier("connection.signIn")
    }

    /// Google turned Fitbit off: the notice says so, what is left is to
    /// disconnect.
    @ViewBuilder
    private var retired: some View {
        if let retirement = store.retirement {
            FitbitRetirementNotice(retirement: retirement)
        }
        if store.status?.connected == true {
            IntegrationDisconnectButton(providerName: provider.displayName) {
                await store.disconnect()
            }
        }
    }

    @ViewBuilder
    private var connected: some View {
        if let lastSync = store.status?.lastSync {
            Text("Last sync \(lastSync.formatted(.relative(presentation: .named)))")
                .hlText(.rowSubtitle)
        }
        if let line = Self.keyLine(store.status?.keyExpiry) {
            Text(verbatim: line)
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("connection.keyExpiry")
        }
        if let health = store.status?.health {
            ConnectionHealthSection(health: health, action: healthAction, isWorking: store.isWorking) { action in
                Task { await perform(action) }
            }
        }
        HLButton(
            "integration.sync.button",
            systemImage: "arrow.triangle.2.circlepath",
            variant: .secondary,
            width: .fitted,
            isLoading: store.isWorking
        ) {
            Task { await store.syncNow() }
        }
        .accessibilityIdentifier("integration.sync.button")
        ManualSyncStatusRow(state: store.syncState, providerName: provider.displayName)
        HLButton(
            "integration.test.button",
            systemImage: "checkmark.shield",
            variant: .secondary,
            width: .fitted,
            isLoading: store.isWorking
        ) {
            Task { await store.testConnection() }
        }
        .accessibilityIdentifier("integration.test.button")
        if let result = store.lastTestResult {
            ConnectionTestRow(result: result)
        }
        IntegrationDisconnectButton(providerName: provider.displayName) {
            await store.disconnect()
        }
    }

    /// A connection with a key is renewed in the form under "Advanced", which
    /// is open then; a button would only lead there.
    private var healthAction: ConnectionHealth.Action? {
        store.needsNewDetails ? nil : store.nextStep
    }

    private func perform(_ action: ConnectionHealth.Action) async {
        switch action {
        case .reconnect: await signIn()
        case .resume: await store.resume()
        }
    }

    private func signIn() async {
        await store.signIn(baseURL: container?.environment.baseURL)
        if store.isConnected == true { refreshTick &+= 1 }
    }

    /// When the key ends. Without a known end there is nothing to say.
    nonisolated static func keyLine(_ expiry: ConnectionKeyExpiry?) -> String? {
        guard let expiry, let end = expiry.expiresAt else { return nil }
        let day = HLDateFormat.date(end)
        return switch expiry.state {
        case "ok": String(localized: "connection.key.validUntil \(day)")
        case "expiring": String(localized: "connection.key.expiring \(day)")
        case "expired": String(localized: "connection.key.expired \(day)")
        default: nil
        }
    }

    // MARK: - Advanced

    /// New details for a connection that has some, and the person's own app
    /// where the server has one for everybody. While the page asks for either
    /// anyway there is nothing more to unfold.
    private var hasAdvanced: Bool {
        switch store.stage {
        case .connected: true
        case .signIn: true
        case .loading, .retired, .needsOwnApp, .details: false
        }
    }

    private var isAdvancedOpen: Bool {
        showsAdvanced ?? (store.needsNewDetails || !store.draft.isEmpty)
    }

    @ViewBuilder
    private var advanced: some View {
        HLLinkButton("Advanced", isExpanded: isAdvancedOpen) {
            showsAdvanced = !isAdvancedOpen
        }
        .accessibilityIdentifier("connection.advanced")
        if isAdvancedOpen {
            if provider.usesSignIn {
                HLCard("integration.byo.title") {
                    if store.hasOwnApp {
                        storedApp
                    } else {
                        ConnectionAppForm(store: store) { finishedBelow($0) }
                    }
                    if failedBelow { failure }
                }
            } else {
                HLCard("connection.replace.title", footer: "connection.form.footer") {
                    ConnectionDetailsForm(store: store, saves: "integration.byo.save") { finishedBelow($0) }
                    if failedBelow { failure }
                }
            }
        }
    }

    @ViewBuilder
    private var storedApp: some View {
        Text("integration.byo.set")
            .hlText(.prose)
        HLDeleteButton(
            "integration.byo.remove",
            form: .page,
            width: .fitted,
            action: .confirmed(title: "settings.integration.removeCredentials.confirm.title") {
                await store.deleteCredentials()
            }
        )
        .disabled(store.isWorking)
        .accessibilityIdentifier("integration.byo.remove")
    }
}

/// The state of a connection in one or two words, for a card head and for a
/// row of the Integrations list.
struct ConnectionPill: View {
    let store: ConnectionStore
    var form: HLBadge.Form = .capsule

    var body: some View {
        if let state = Self.state(stage: store.stage, health: store.status?.health, failed: store.error != nil) {
            HLStatusPill(state, form: form)
        }
    }

    /// `nil`: nothing to say. A failed first read has its sentence in the
    /// card, "Checking" would stay forever.
    nonisolated static func state(stage: ConnectionStage, health: ConnectionHealth?, failed: Bool) -> HLStatusPill.State? {
        switch stage {
        case .loading:
            failed ? nil : .unknown(label: String(localized: "Checking"))
        case .retired:
            .disconnected(label: String(localized: "integration.fitbit.retired.pill"))
        case .connected:
            health.map { ConnectionHealthPresentation(health: $0).pill } ?? .connected(label: String(localized: "Connected"))
        case .needsOwnApp, .signIn, .details:
            .disconnected(label: String(localized: "Not connected"))
        }
    }
}

/// What the live test said.
struct ConnectionTestRow: View {
    let result: ConnectionTestResult

    var body: some View {
        HStack(spacing: HLSpace.md) {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(result.ok ? HLColor.statusOK : HLColor.statusBad)
                .accessibilityHidden(true)
            Text(result.ok ? "integration.test.ok" : "integration.test.failed")
                .hlText(.prose)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("connection.testResult")
    }
}
