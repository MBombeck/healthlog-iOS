import SwiftUI
#if canImport(SafariServices)
    import SafariServices
#endif

struct WithingsIntegrationScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(WithingsIntegrationStore.self) private var store
    @State private var refreshTick: Int = 0

    var body: some View {
        liveBody
    }

    /// **UI-Standard U2 — Gerüst C→A.** Bis U2 ein handgebautes
    /// `ScrollView` + `HLCard` im `.elevated`-Stil: anderes Karten-Primitive,
    /// handgebauter 17-pt-Kartenkopf, **kein** unterer Seitenrand. Liegt jetzt
    /// auf `HLPage` + `HLCard`.
    private var liveBody: some View {
        HLPage {
            // No app sync footer; the card says when this
            // provider last synced.
            connectionCard
        }
        .navigationTitle("Withings")
        // Integrations detail canon is `.inline` (uniform with AppleHealthIntegrationDetailScreen).
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadStatus() }
        .hlRefresh(in: .scrollView) {
            await store.loadStatus()
            refreshTick &+= 1
        }
        // Success-tick confirms pull-to-refresh round-trip.
        .sensoryFeedback(.success, trigger: refreshTick)
    }

    /// Status + Aktionen in einer Karte. Der Zustand („Verbunden" / „Nicht
    /// verbunden") wandert vom handgebauten Kartenkopf auf die `HLStatusPill`
    /// im Trailing-Slot — dasselbe Bild wie auf der Integrationen-Liste.
    private var connectionCard: some View {
        HLCard(
            "Withings",
            trailing: { statusPill },
            content: { connectionBody }
        )
    }

    @ViewBuilder
    private var statusPill: some View {
        switch IntegrationConnectedState.withings(store.status) {
        case .some(true):
            // The pill follows `health.state` when the server sends it.
            if let health = store.status?.health {
                HLStatusPill(ConnectionHealthPresentation(health: health).pill)
            } else {
                HLStatusPill(.connected(label: String(localized: "Connected")))
            }
        case .some(false):
            HLStatusPill(.disconnected(label: String(localized: "Not connected")))
        case .none:
            // "Checking" only while it is: after a failed read the
            // sentence below says what happened, and the pill stays away.
            if store.error == nil {
                HLStatusPill(.unknown(label: String(localized: "Checking")))
            }
        }
    }

    private var connectionBody: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            if let status = store.status, status.connected {
                // Without a sync there is nothing to say; a dash read as a gap.
                if let lastSync = status.lastSyncedAt {
                    Text("Last sync \(lastSync.formatted(.relative(presentation: .named)))")
                        .hlText(.rowSubtitle)
                }
                if let health = status.health {
                    ConnectionHealthSection(
                        health: health,
                        supportedActions: [.reconnect, .resume],
                        isWorking: store.isWorking
                    ) { action in
                        Task {
                            switch action {
                            case .reconnect: await beginConnect()
                            case .resume: await store.resume()
                            }
                        }
                    }
                }
                // „Jetzt synchronisieren" ist eine wiederholbare
                // Verwaltungsaktion, nicht das Commit des Flows.
                HLButton(
                    "Sync now",
                    systemImage: "arrow.triangle.2.circlepath",
                    variant: .secondary,
                    width: .fitted,
                    isLoading: store.isWorking
                ) {
                    Task { await store.syncNow() }
                }
                IntegrationDisconnectButton(providerName: "Withings") {
                    await store.disconnect()
                }
            } else {
                // Audit-Gruppe 3 — die Caption „Tippe unten, um zu verbinden."
                // ist ersatzlos gefallen: der Knopf beschriftet sich selbst.
                // „Verbinden" ist das eine `.primary` dieses Screens.
                HLButton("Connect Withings", systemImage: "link", variant: .primary, width: .fitted, isLoading: store.isWorking) {
                    Task { await beginConnect() }
                }
            }

            // A sentence for people, never the decoder's text
            // (`localizedDescription` carried "DecodingError.keyNotFound…").
            // The failed route and its error id are in "Support-Info
            // kopieren" (RecentFailureLog).
            if let error = store.error {
                Text(error.userFacingDescription)
                    .font(.hlCaption)
                    .foregroundStyle(HLColor.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.withings.error")
            }
        }
    }

    private func beginConnect() async {
        // Needs a real server or provider: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        // Withings-Connect ist browser-only by design (3-leg OAuth, siehe
        // `05-auth-flows.md §4`): wir öffnen `/api/withings/connect` direkt
        // im System-Browser, der Server setzt das `withings_state`-Cookie und
        // 302't zur Withings-Authorize-URL. Kein POST, kein Response-JSON —
        // bleibt daher in der View (kein Repo-Roundtrip), nur der `isWorking`-
        // Spinner wird über den Store getoggelt.
        guard let baseURL = container?.environment.baseURL else { return }
        let connectURL = baseURL.appendingPathComponent("/api/withings/connect")
        await store.openingExternalConnect {
            #if canImport(UIKit)
                if UIApplication.shared.canOpenURL(connectURL) {
                    await UIApplication.shared.open(connectURL)
                }
            #endif
        }
    }
}

/// Mirror der `GET /api/withings/status`-Response (`03-api-contracts §Withings`).
/// `connected` + `lastSyncedAt` reichen für den Settings-Surface; weitere
/// Felder dekodieren wir tolerant (alle optional), damit zusätzliche Server-
/// Felder iOS nicht brechen.
///
/// Der Verbindungszustand kommt nur noch aus `health`. Die veralteten
/// Felder `tokenExpired` und `hasActivityScope` (v1.43 deprecated, v1.44
/// entfernt) liest diese Struktur nicht mehr.
public struct WithingsStatus: Codable, Sendable {
    public let connected: Bool
    public let configured: Bool?
    public let lastSyncedAt: Date?
    public let connectedAt: Date?
    public let tokenRefreshFailed: Bool?
    public let tokenExpiresAt: Date?
    public let scope: String?
    /// The server's unified connection state (v1.42.4+).
    public let health: ConnectionHealth?

    public init(
        connected: Bool,
        configured: Bool?,
        lastSyncedAt: Date?,
        connectedAt: Date?,
        tokenRefreshFailed: Bool?,
        tokenExpiresAt: Date?,
        scope: String?,
        health: ConnectionHealth? = nil
    ) {
        self.connected = connected
        self.configured = configured
        self.lastSyncedAt = lastSyncedAt
        self.connectedAt = connectedAt
        self.tokenRefreshFailed = tokenRefreshFailed
        self.tokenExpiresAt = tokenExpiresAt
        self.scope = scope
        self.health = health
    }

    private enum CodingKeys: String, CodingKey {
        case connected, configured, lastSyncedAt, connectedAt, tokenRefreshFailed, tokenExpiresAt, scope, health
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connected = try c.decode(Bool.self, forKey: .connected)
        configured = try c.decodeIfPresent(Bool.self, forKey: .configured)
        lastSyncedAt = try c.decodeIfPresent(Date.self, forKey: .lastSyncedAt)
        connectedAt = try c.decodeIfPresent(Date.self, forKey: .connectedAt)
        tokenRefreshFailed = try c.decodeIfPresent(Bool.self, forKey: .tokenRefreshFailed)
        tokenExpiresAt = try c.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        health = ConnectionHealth.tolerant(from: c, forKey: .health)
    }
}
