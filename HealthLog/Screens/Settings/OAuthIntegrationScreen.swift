import SwiftUI
#if canImport(SafariServices)
    import SafariServices
#endif

/// Connect / manage surface for the server-OAuth wearables **Oura**, **Polar**
/// and **Fitbit** (Google Health). Mirrors ``WithingsIntegrationScreen`` — a
/// pure backend (B) surface: the connect flow is a server-brokered 3-leg OAuth
/// (`GET /api/<provider>/connect`, a 302 redirect).
///
/// The data these providers sync (`MeasurementSource`) already flows
/// server-side; this is the missing iOS manage card (web-parity ❌-7).
///
/// **UI-Standard U2 — Gerüst C→A.** Diese Seite lief bis U2 auf einem
/// handgebauten `ScrollView` + `HLCard` im `.elevated`-Stil: anderes Karten-
/// Primitive (16 pt statt 14 pt Innenabstand, 1 pt volle Kontur statt 0,5 pt
/// bei 0,6), handgebauter 17-pt-Kartenkopf und **kein** unterer Seitenrand.
/// Sie liegt jetzt auf `HLPage` + `HLCard` wie ihr migriertes
/// fünftes Geschwister ``AppleHealthIntegrationDetailScreen``.
///
/// **Der durchgereichte Provider-Satz ist weg.** „Schlaf, Readiness und
/// Aktivität aus deinem Oura-Konto importieren." stand als Karten-Untertitel
/// auf der Integrationen-Liste *und* wurde als `subtitle:`-Parameter hierher
/// durchgereicht und erneut gemalt (Audit-Gruppe 2, 8 Fundstellen / 4 Sätze).
/// Die Heimat ist die Liste — dort fällt die Navigationsentscheidung. Der
/// Parameter existiert nicht mehr; `integration.oauth.howItWorks` erklärt
/// dasselbe Thema hier konkret.
struct OAuthIntegrationScreen<Store: OAuthIntegrationStoreProtocol & Observable & AnyObject>: View {
    @Environment(\.appContainer) private var container
    @Environment(Store.self) private var store

    let displayName: String

    @State private var refreshTick: Int = 0
    /// BYO-credential form drafts — held transiently only; the secret never
    /// reaches disk and is cleared once saved (server stores it encrypted).
    @State private var clientIdDraft: String = ""
    @State private var clientSecretDraft: String = ""

    var body: some View {
        liveBody
    }

    private var liveBody: some View {
        // No sync footer: the card's "Last sync" line is the
        // provider's sync, the app's own sync state has no bearing here.
        HLPage {
            connectionCard
            if showsCredentialsCard {
                credentialsCard
            }
        }
        .navigationTitle(Text(displayName))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadStatus()
            await store.loadCredentialsStatus()
        }
        .hlRefresh(in: .scrollView) {
            await store.loadStatus()
            await store.loadCredentialsStatus()
            refreshTick &+= 1
        }
        .sensoryFeedback(.success, trigger: refreshTick)
    }

    // MARK: - Connection

    /// Status + Aktionen in einer Karte: der Kartenkopf trägt den Provider, die
    /// `HLStatusPill` den Zustand (vorher ein handgebauter 17-pt-Titel
    /// „Verbunden" / „Nicht verbunden"), der Footer die Datenschutz-Aussage.
    /// Die Aussage ist ein Satz (Anmeldung im Browser, das Passwort
    /// sieht HealthLog nie) und steht nur, solange noch nicht verbunden ist;
    /// Token und Server sind aus dem Text.
    private var connectionCard: some View {
        HLCard(
            // The page is named after the service; the card says its state.
            "Status",
            footer: store.isConnected == true || store.isRetired ? nil : "integration.oauth.howItWorks",
            trailing: { statusPill },
            content: { connectionBody }
        )
    }

    /// The own-credentials card is an instance-admin tool: it shows
    /// while the provider is not connected (the instance may need its own app)
    /// or while own credentials are stored (so they can be removed), never
    /// beside a connection that already works without them.
    private var showsCredentialsCard: Bool {
        // After the Fitbit turndown there is nothing left
        // to connect, so no own-app form either; stored credentials can still
        // be removed.
        if store.isRetired { return store.hasOwnCredentials == true }
        return store.isConnected != true || store.hasOwnCredentials == true
    }

    @ViewBuilder
    private var statusPill: some View {
        if store.isRetired {
            HLStatusPill(.disconnected(label: String(localized: "integration.fitbit.retired.pill")))
        } else {
            connectionPill
        }
    }

    @ViewBuilder
    private var connectionPill: some View {
        switch store.isConnected {
        case .some(true):
            // A connected provider's pill follows `health.state`; a
            // server without `health` keeps the plain "Connected".
            if let health = store.status?.health {
                HLStatusPill(ConnectionHealthPresentation(health: health).pill)
            } else {
                HLStatusPill(.connected(label: String(localized: "Connected")))
            }
        case .some(false):
            HLStatusPill(.disconnected(label: String(localized: "Not connected")))
        case .none:
            // "Checking" only while it is, not after a failed read.
            if store.error == nil {
                HLStatusPill(.unknown(label: String(localized: "Checking")))
            }
        }
    }

    private var connectionBody: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            if let retirement = store.retirement {
                FitbitRetirementNotice(retirement: retirement)
            }
            // R2 Folge/Status — die einzige Zeile, die der Kartenkopf nicht
            // schon trägt. Die frühere „Tippe unten, um zu verbinden."-Caption
            // im Nicht-verbunden-Zweig (Audit-Gruppe 3) ist ersatzlos gefallen:
            // der Knopf darunter beschriftet sich selbst.
            if let status = store.status, status.connected {
                // Without a sync there is nothing to say; a dash read as a gap.
                if let lastSync = status.lastSync {
                    Text("Last sync \(lastSync.formatted(.relative(presentation: .named)))")
                        .hlText(.rowSubtitle)
                }
                if let health = status.health, !store.isRetired {
                    ConnectionHealthSection(
                        health: health,
                        supportedActions: supportedHealthActions,
                        isWorking: store.isWorking
                    ) { action in
                        Task { await perform(action) }
                    }
                }
            }
            actions
            if let result = store.lastTestResult {
                testResultRow(result)
            }
            if let error = store.error {
                // A sentence for people, never the decoder's text; the
                // route and error id are in "Support-Info kopieren".
                Text(error.userFacingDescription)
                    .font(.hlCaption)
                    .foregroundStyle(HLColor.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - BYO credentials (per-user OAuth client id/secret)

    /// Lets a self-hoster register their OWN OAuth app credentials so the connect
    /// flow works on an instance without a shared env app. On managed cloud this
    /// is optional (the env app is the default); the copy says so.
    private var credentialsCard: some View {
        HLCard(
            "integration.byo.title",
            subtitle: "integration.byo.subtitle"
        ) {
            if store.hasOwnCredentials == true {
                HStack(spacing: HLSpace.md) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(HLColor.statusOK)
                    Text("integration.byo.set")
                        .hlText(.prose)
                }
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
            } else {
                TextField(String(localized: "integration.byo.clientId.placeholder"), text: $clientIdDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .hlFieldPlate()
                    .accessibilityIdentifier("integration.byo.clientId")
                SecureField(String(localized: "integration.byo.clientSecret.placeholder"), text: $clientSecretDraft)
                    .hlSecretEntry()
                    .hlFieldPlate()
                    .accessibilityIdentifier("integration.byo.clientSecret")
                // Nachgeordnete Vollbreiten-Aktion: das `.primary` dieses
                // Screens ist „Verbinden" in der Karte darüber.
                HLButton("integration.byo.save", variant: .secondary, width: .fitted, isLoading: store.isWorking) {
                    Task { await saveCredentials() }
                }
                .disabled(!canSaveCredentials || store.isWorking)
                .accessibilityIdentifier("integration.byo.save")
            }
        }
    }

    private var canSaveCredentials: Bool {
        !clientIdDraft.trimmingCharacters(in: .whitespaces).isEmpty
            && !clientSecretDraft.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func saveCredentials() async {
        let ok = await store.saveCredentials(
            clientId: clientIdDraft.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if ok {
            clientIdDraft = ""
            clientSecretDraft = ""
            refreshTick &+= 1
        }
    }

    private func testResultRow(_ result: ConnectionTestResult) -> some View {
        HStack(spacing: HLSpace.md) {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(result.ok ? HLColor.statusOK : HLColor.statusBad)
            if result.ok, let latency = result.latencyMs {
                Text(
                    // Interpolates a runtime latency number.
                    verbatim: String(
                        format: NSLocalizedString(
                            "integration.test.ok_latency",
                            comment: "Connection test OK; %d is the latency in ms."
                        ),
                        latency
                    )
                )
                .hlText(.prose)
            } else {
                Text(result.ok ? "integration.test.ok" : "integration.test.failed")
                    .hlText(.prose)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if store.isRetired {
            // Google turned Fitbit off: connect, sync and
            // test are gone for good. Disconnecting stays; the data stays too.
            if store.status?.connected == true {
                IntegrationDisconnectButton(providerName: displayName) {
                    await store.disconnect()
                }
            }
        } else if let status = store.status, status.connected {
            if store.supportsManualSync {
                // CU-35 (1) — every server-OAuth provider has `POST
                // /api/<provider>/sync` since v1.32.28, not just Fitbit.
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
                ManualSyncStatusRow(state: store.syncState, providerName: displayName)
            }
            if store.supportsConnectionTest {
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
            }
            IntegrationDisconnectButton(providerName: displayName) {
                await store.disconnect()
            }
        } else {
            // „Verbinden" ist auf jedem Integrations-Screen die
            // abschließende Commit-Aktion und damit das eine `.primary`.
            HLButton(
                // Interpolates the runtime provider name (server
                // value) — paint verbatim, never re-resolve as a key.
                Text(verbatim: String(
                    format: NSLocalizedString(
                        "integration.connectProvider",
                        comment: "Connect button label; %@ is the provider name (Oura/Polar/Fitbit)."
                    ),
                    displayName
                )),
                systemImage: "link",
                variant: .primary,
                width: .fitted,
                isLoading: store.isWorking
            ) {
                Task { await beginConnect() }
            }
        }
    }

    /// Reconnect is the browser connect flow every provider has; resume
    /// only where the server has a resume route.
    private var supportedHealthActions: Set<ConnectionHealth.Action> {
        store.supportsResume ? [.reconnect, .resume] : [.reconnect]
    }

    private func perform(_ action: ConnectionHealth.Action) async {
        switch action {
        case .reconnect: await beginConnect()
        case .resume: await store.resume()
        }
    }

    private func beginConnect() async {
        // Needs a real server or provider: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        // Server-OAuth connect is browser-only by design (3-leg OAuth, same as
        // Withings): we open `/api/<provider>/connect` directly in the system
        // browser; the server sets its state cookie and 302's to the provider's
        // authorize URL. No POST, no response JSON — stays in the View, only the
        // `isWorking` spinner is toggled via the store.
        guard let baseURL = container?.environment.baseURL else { return }
        let connectURL = baseURL.appendingPathComponent("/api/\(store.provider.rawValue)/connect")
        await store.openingExternalConnect {
            #if canImport(UIKit)
                if UIApplication.shared.canOpenURL(connectURL) {
                    await UIApplication.shared.open(connectURL)
                }
            #endif
        }
    }
}
