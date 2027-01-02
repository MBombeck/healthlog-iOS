import SwiftUI

/// Pure, data-driven per-provider connected-state derivation for the
/// integrations list badges. Kept off the View so the predicate is unit-
/// testable. `nil` ⇒ status not loaded yet (render the calm `.unknown` pill,
/// never a false "Connected").
enum IntegrationConnectedState {
    /// Withings is connected when the server status reports `connected`.
    static func withings(_ status: WithingsStatus?) -> Bool? {
        status.map(\.connected)
    }

    /// WHOOP is connected only when the credentials are configured AND the
    /// OAuth link is live — mirrors `WhoopIntegrationStore.stage == .connected`.
    static func whoop(_ status: WhoopStatus?) -> Bool? {
        guard let status else { return nil }
        return (status.configured ?? false) && status.connected
    }
}

/// `/settings/integrations` — Integrationen. Ships the integrations with real
/// connect/sync paths: Apple Health (pulled up from the legacy "Apple Health"
/// section of the old monolithic SettingsScreen), Withings and WHOOP (each a
/// full sub-screen).
///
/// **No MoodLog integration.** The MoodLog placeholder PB3 once
/// shipped here is permanently gone (operator: unused + confusing, handled
/// elsewhere). Do NOT re-add a MoodLog integration row — mood lives in its own
/// surface, not as a connectable provider on this page.
///
/// Withings has a dedicated full-screen sub (`WithingsIntegrationScreen`) —
/// we route into it from a single nav row rather than duplicating its
/// connect/sync/disconnect surface here.
///
/// The Apple-Health-Import card (a permanently-disabled
/// "Coming soon v0.6" placeholder pushing a no-op CTA screen) was REMOVED — it
/// read as abandoned stub UI. The real one-shot ZIP-import path lands in its own
/// wave against the live `/api/import/apple-health-export` endpoint, which
/// re-introduces the entry point wired to a working CTA.
struct SettingsIntegrationsScreen: View {
    @Environment(HKReadinessStore.self) private var hkReadiness
    @Environment(WithingsIntegrationStore.self) private var withings
    @Environment(WhoopIntegrationStore.self) private var whoop
    // v1.18.7 web-parity (❌-7) — the four additional server-OAuth /
    // self-hoster integrations whose data already flows server-side but had no
    // iOS manage card. Each mirrors the Withings/WHOOP Store→Repo→Screen shape.
    @Environment(OuraIntegrationStore.self) private var oura
    @Environment(PolarIntegrationStore.self) private var polar
    @Environment(FitbitIntegrationStore.self) private var fitbit
    // v1.28.11 — Strava workout/activity connector.
    @Environment(StravaIntegrationStore.self) private var strava
    @Environment(NightscoutIntegrationStore.self) private var nightscout
    @Environment(\.appContainer) private var container
    @Environment(\.deviceProfile) private var deviceProfile
    /// The `dawarich` entry of the consolidated status,
    /// display only. `nil` until read, on a server that does not list it, and
    /// after a failed read: the row then stays away.
    @State private var dawarich: DawarichIntegrationPayload.Entry?
    @State private var refreshTick: Int = 0
    /// Whether the HealthKit sheet is answered, so the row and the Apple
    /// Health page state the same connection.
    @State private var sheetAnswered: Bool?
    /// Server 1.50.0 (`integrations.overview`): the rows as the server sends
    /// them. With an answer the list below is the server's, sources first;
    /// without the key or an answer the provider rows stand as before.
    @State private var overviewModel = IntegrationOverviewModel()
    /// Through ``ObservedDefaultsString``, not `@AppStorage`: the dotted key
    /// ran this view on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    private var overviewIsOpen: Bool {
        ServerFeatureKeys.isOpen(.integrationsOverview, in: featureKeys)
    }

    /// Whether this device can connect Apple Health; the overview's
    /// `apple-health` row then leads to its page, else it carries a note.
    private var deviceConnectsAppleHealth: Bool {
        #if DEBUG
            if Server150PackFixtures.deviceWithoutHealthKit { return false }
        #endif
        // The service is there only on a device that reads HealthKit; it
        // answers `HKHealthStore.isHealthDataAvailable()`.
        #if canImport(HealthKit)
            let available = (container?.healthKit as? any HealthKitServiceProtocol)?.isAvailable() ?? false
        #else
            let available = false
        #endif
        return IntegrationOverviewPresentation.deviceConnectsAppleHealth(
            policy: HealthKitAvailabilityPolicy(idiom: deviceProfile.idiom),
            healthDataAvailable: available
        )
    }

    var body: some View {
        HLPage {
            if let overview = overviewModel.overview {
                IntegrationOverviewList(overview: overview, deviceConnectsAppleHealth: deviceConnectsAppleHealth)
            } else if !overviewIsOpen || overviewModel.hasSettled {
                providerCards
            }
            if fitbit.showsRemovalNotice {
                fitbitRemovalCard
            }
        }
        .navigationTitle("Integrations")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // With the key the server's rows come first, so the page is not
            // blank while HealthKit answers.
            if overviewIsOpen { await loadServerStatuses() }
            await hkReadiness.refresh()
            sheetAnswered = await hkReadiness.authorizationSheetAnswered()
            if !overviewIsOpen { await loadServerStatuses() }
        }
        .hlRefresh(in: .scrollView) {
            await hkReadiness.refresh()
            sheetAnswered = await hkReadiness.authorizationSheetAnswered()
            await loadServerStatuses()
            refreshTick &+= 1
        }
        // Success-tick confirms pull-to-refresh round-trip.
        .sensoryFeedback(.success, trigger: refreshTick)
        // The key can arrive while the page is open (the version read after
        // a sign-in or a server update): the list then becomes the server's.
        .onChange(of: overviewIsOpen) {
            Task { await loadServerStatuses() }
        }
    }

    /// The list the app builds itself from the provider status routes: a
    /// server before 1.50.0, or one whose overview could not be read.
    @ViewBuilder
    private var providerCards: some View {
        appleHealthCard
        // W-B187 (Settings consolidation §A.3) — the Apple-Health-Import peer
        // row was FOLDED INTO `AppleHealthIntegrationDetailScreen` (the one
        // "Apple Health" detail page), so the Integrations list shows ONE
        // "Apple Health" row instead of two confusing peers. The one-shot
        // export.zip importer is now reached from inside that detail page.
        servicesCard
    }

    /// Loads every server-backed integration's status. Sequential on the main
    /// actor — the stores are `@MainActor @Observable`, and Settings status
    /// reads are low-rate, so a serial walk keeps it simple and isolation-safe.
    private func loadServerStatuses() async {
        await overviewModel.load(api: container?.api, isOpen: overviewIsOpen)
        if overviewModel.overview != nil {
            // The rows are the server's; only the Fitbit removal note below
            // still reads a provider route.
            await fitbit.loadStatus()
            return
        }
        await withings.loadStatus()
        await whoop.loadStatus()
        await oura.loadStatus()
        await polar.loadStatus()
        await fitbit.loadStatus()
        await strava.loadStatus()
        await nightscout.loadStatus()
        if let api = container?.api {
            dawarich = try? await MovementRepository(api: api).integrationEntry()
        }
    }

    // MARK: - Apple Health

    /// **v0.11 Settings-IA-Restructure:** der frühere inline Apple-Health-Block
    /// (Status-Pill + Connect + Sync-now + Datentyp-Toggles + Transparenz-Rows)
    /// ist auf `AppleHealthIntegrationDetailScreen` gewandert. Die Integrationen-
    /// Liste liest jetzt uniform: jede Integration = eine Row → eigene
    /// Detailseite (wie Withings). Die Status-Pill bleibt hier als Trailing-
    /// Badge sichtbar, damit der Verbindungsstand auf einen Blick lesbar ist.
    ///
    /// One row, one heading: "Apple Health" over "Apple Health
    /// öffnen" said the name twice. The card is its row now, with the state
    /// and the chevron like the services below.
    private var appleHealthCard: some View {
        HLCard { appleHealthRow }
    }

    /// Eine Ableitung, ein Maler — siehe ``HealthKitStatusPill``. Diese Fläche
    /// malte `.partiallyGranted` unbesehen rot, während dieselbe Lage eine
    /// Ebene tiefer „Verbunden“ las (Betreiber-Befund 2026-07-31).
    ///
    /// In a row the state is text (Z5a), the capsule belongs to a card head.
    private var appleHealthPill: some View {
        HealthKitStatusPill(
            status: AppleHealthIntegrationDetailScreen.shownStatus(
                hkReadiness.surfaceStatus,
                action: hkReadiness.connectionAction(sheetAnswered: sheetAnswered)
            ),
            form: .text
        )
    }

    /// R8/R10 — war eine handgebaute Chevron-Zeile; das Trailing-Glyph gehört
    /// jetzt dem Primitive, und `.push` kapselt den `NavigationLink`.
    @ViewBuilder
    private var appleHealthRow: some View {
        if HealthKitAvailabilityPolicy(idiom: deviceProfile.idiom).offersAuthorization {
            HLSettingsActionRow(
                icon: "heart.fill",
                title: "Apple Health",
                subtitle: "Read and write access to vitals",
                presents: .push,
                // A value, so the page survives the privacy shield.
                value: SettingsRoute.appleHealthDetail,
                trailing: { appleHealthPill }
            )
            .accessibilityIdentifier("settings.integrations.appleHealthRow")
        } else {
            // No status pill: there is no connection to report on this device.
            HLSettingsActionRow(
                icon: "heart.fill",
                title: "Apple Health",
                subtitle: "health.padNotice.row",
                presents: .push,
                value: SettingsRoute.appleHealthDetail
            )
            .accessibilityIdentifier("settings.integrations.appleHealthRow")
        }
    }

    // W-B187 (Settings consolidation §A.3) — `appleHealthImportCard` was folded
    // into `AppleHealthIntegrationDetailScreen`; the import is no longer a peer
    // row on this list.

    // MARK: - Generic connected badge

    /// Data-driven connected badge shared by every server-backed integration
    /// row (Withings, WHOOP, …). One connected-status input per row — the row
    /// shows "Connected" iff that provider is actually connected. Before the
    /// status loads (`isConnected == nil`) it stays in the calm `.unknown`
    /// state so no false "Connected" flashes.
    ///
    /// `failed`: the status read failed. "Checking" would then stay
    /// forever, so the row shows no state until a read succeeds.
    @ViewBuilder
    private func connectedPill(isConnected: Bool?, health: ConnectionHealth? = nil, failed: Bool = false) -> some View {
        switch isConnected {
        case .some(true):
            // A connected provider reads its state from `health`;
            // without it (server before v1.42.4) the plain "Connected".
            if let health {
                HLStatusPill(ConnectionHealthPresentation(health: health).pill, form: .text)
            } else {
                HLStatusPill(.connected(label: String(localized: "Connected")), form: .text)
            }
        case .some(false):
            HLStatusPill(.disconnected(label: String(localized: "Not connected")), form: .text)
        case .none:
            if !failed {
                HLStatusPill(.unknown(label: String(localized: "Checking")), form: .text)
            }
        }
    }

    /// Withings is connected when the server status reports `connected`.
    private var withingsConnected: Bool? {
        IntegrationConnectedState.withings(withings.status)
    }

    /// WHOOP is connected when the credentials are configured AND the OAuth
    /// link is live — mirrors `WhoopIntegrationStore.stage == .connected`.
    private var whoopConnected: Bool? {
        IntegrationConnectedState.whoop(whoop.status)
    }

    // MARK: - Services

    /// **One list instead of seven cards.** Withings, WHOOP,
    /// Oura, Polar, Fitbit, Nightscout (v1.18.7 web parity) and Strava
    /// (v1.28.11, #46) each had a card of its own: title, an "Import … from
    /// your … account" subtitle cut after one line, the status pill, and a
    /// single "Open …" row. They are rows of one card now: the provider's
    /// name, its state as text, the chevron. Each provider has a symbol of
    /// its own (a scale for Withings, a strap's heart for WHOOP, a sports
    /// watch for Polar), so no two rows look alike.
    private var servicesCard: some View {
        HLCard("settings.integrations.services") {
            serviceRow("Withings", icon: "scalemass.fill", identifier: "settings.integrations.withingsRow", route: .withings) {
                connectedPill(isConnected: withingsConnected, health: withings.status?.health, failed: withings.error != nil)
            }
            serviceRow("WHOOP", icon: "bolt.heart.fill", identifier: "settings.integrations.whoopRow", route: .whoop) {
                connectedPill(isConnected: whoopConnected, health: whoop.status?.health, failed: whoop.error != nil)
            }
            serviceRow("Oura", icon: "moon.fill", identifier: "settings.integrations.ouraRow", route: .oura) {
                connectedPill(isConnected: oura.isConnected, health: oura.status?.health, failed: oura.error != nil)
            }
            serviceRow("Polar", icon: "stopwatch.fill", identifier: "settings.integrations.polarRow", route: .polar) {
                connectedPill(isConnected: polar.isConnected, health: polar.status?.health, failed: polar.error != nil)
            }
            // After the turndown the row says so; an account
            // that never had Fitbit is not offered the row at all. From
            // server 1.48.0 Fitbit is gone from the list; the removal note
            // below takes its place where the server asks for it.
            if fitbit.isOffered {
                serviceRow("Fitbit", icon: "figure.walk", identifier: "settings.integrations.fitbitRow", route: .fitbit) {
                    if fitbit.isRetired {
                        HLStatusPill(.disconnected(label: String(localized: "integration.fitbit.retired.pill")), form: .text)
                    } else {
                        connectedPill(isConnected: fitbit.isConnected, health: fitbit.status?.health, failed: fitbit.error != nil)
                    }
                }
            }
            serviceRow("Strava", icon: "figure.outdoor.cycle", identifier: "settings.integrations.stravaRow", route: .strava) {
                connectedPill(isConnected: strava.isConnected, health: strava.status?.health, failed: strava.error != nil)
            }
            serviceRow("Nightscout", icon: "drop.circle.fill", identifier: "settings.integrations.nightscoutRow", route: .nightscout) {
                connectedPill(isConnected: nightscout.isConnected, health: nightscout.status?.health, failed: nightscout.error != nil)
            }
            dawarichRow
        }
    }

    /// Server 1.48.0 removed Fitbit. An account that held a Fitbit
    /// connection sees the turndown once, in the same words as the old Fitbit
    /// page, until it closes the note; closing clears it on the server too.
    private var fitbitRemovalCard: some View {
        HLCard(object: Text(verbatim: "Fitbit"), trailing: {
            HLDismissButton {
                Task { await fitbit.dismissRemovalNotice() }
            }
            .accessibilityIdentifier("integration.fitbit.removalNotice.dismiss")
        }, content: {
            FitbitRetirementNotice(retirement: .retiredByRefusal)
        })
        .accessibilityIdentifier("settings.integrations.fitbitRemovalNotice")
    }

    /// Dawarich is connected on the web; the app shows
    /// its state and nothing to tap. Its days appear under Environment.
    @ViewBuilder
    private var dawarichRow: some View {
        if let dawarich {
            HLSettingsRow(
                icon: "location.circle.fill",
                title: "Dawarich",
                subtitle: dawarich.connected ? nil : "integration.dawarich.webOnly"
            ) {
                connectedPill(isConnected: dawarich.connected, health: dawarich.health)
            }
            .accessibilityIdentifier("settings.integrations.dawarichRow")
        }
    }

    /// One provider: chip, name, status pill, chevron into its detail screen.
    /// Pushed as a value (``IntegrationRoute``), resolved by
    /// ``IntegrationRouteDestination`` on the More stack, so the provider page
    /// comes back after the privacy shield.
    private func serviceRow(
        _ name: LocalizedStringKey,
        icon: String,
        identifier: String,
        route: IntegrationRoute,
        @ViewBuilder pill: () -> some View
    ) -> some View {
        HLSettingsActionRow(icon: icon, title: name, presents: .push, value: SettingsRoute.integration(route), trailing: pill)
            .accessibilityIdentifier(identifier)
    }

    // The legacy `statRow` helper was removed alongside the
    // Apple Health card rebuild — the new hierarchy stack uses `Text`
    // primitives at `hlSubhead` (description) and `hlCaption` (status
    // line) directly. Withings + Apple-Health-Import + HK-Diagnostics
    // surfaces don't render stat-rows.
}

/// The page behind each provider row of Integrations.
struct IntegrationRouteDestination: View {
    let route: IntegrationRoute

    var body: some View {
        switch route {
        case .withings:
            WithingsIntegrationScreen()
        case .whoop:
            WhoopIntegrationScreen()
        case .oura:
            OAuthIntegrationScreen<OuraIntegrationStore>(displayName: "Oura")
        case .polar:
            OAuthIntegrationScreen<PolarIntegrationStore>(displayName: "Polar")
        case .fitbit:
            OAuthIntegrationScreen<FitbitIntegrationStore>(displayName: "Fitbit")
        case .strava:
            OAuthIntegrationScreen<StravaIntegrationStore>(displayName: "Strava")
        case .nightscout:
            NightscoutIntegrationScreen()
        }
    }
}
