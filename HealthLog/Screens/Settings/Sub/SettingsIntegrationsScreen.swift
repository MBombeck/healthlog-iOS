import SwiftUI

/// WHOOP is connected only when the credentials are configured AND the OAuth
/// link is live, mirroring `WhoopIntegrationStore.stage == .connected`. `nil`:
/// not read yet, never a false "Connected". Kept off the view for its test.
enum IntegrationConnectedState {
    static func whoop(_ status: WhoopStatus?) -> Bool? {
        guard let status else { return nil }
        return (status.configured ?? false) && status.connected
    }
}

/// `/settings/integrations` — Integrationen. Ships the integrations with real
/// connect/sync paths: Apple Health (pulled up from the legacy "Apple Health"
/// section of the old monolithic SettingsScreen) and the sources the server
/// fetches from (``ConnectionScreen``, WHOOP with a page of its own).
///
/// **No MoodLog integration.** The MoodLog placeholder PB3 once
/// shipped here is permanently gone (operator: unused + confusing, handled
/// elsewhere). Do NOT re-add a MoodLog integration row — mood lives in its own
/// surface, not as a connectable provider on this page.
///
/// The Apple-Health-Import card (a permanently-disabled
/// "Coming soon v0.6" placeholder pushing a no-op CTA screen) was REMOVED — it
/// read as abandoned stub UI. The real one-shot ZIP-import path lands in its own
/// wave against the live `/api/import/apple-health-export` endpoint, which
/// re-introduces the entry point wired to a working CTA.
struct SettingsIntegrationsScreen: View {
    @Environment(HKReadinessStore.self) private var hkReadiness
    @Environment(ConnectionStores.self) private var connections
    @Environment(WhoopIntegrationStore.self) private var whoop
    @Environment(\.appContainer) private var container
    @Environment(\.deviceProfile) private var deviceProfile
    /// What the consolidated status lists, for the sources an older server
    /// may not have. `nil` until read and after a failed read: their rows
    /// then stay away.
    @State private var listed: ListedConnections?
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

    private var fitbit: ConnectionStore {
        connections[.fitbit]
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
            if VendorMonitorPath.isOffered(
                readsAppleHealth: HealthKitAvailabilityPolicy(idiom: deviceProfile.idiom).offersAuthorization
            ) {
                vendorMonitorCard
            }
            if fitbit.showsRemovalNotice {
                fitbitRemovalCard
            }
        }
        .hlSubpageTitle("Integrations")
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
        await whoop.loadStatus()
        for provider in Self.alwaysThere {
            await connections[provider].loadStatus()
        }
        if let api = container?.api {
            listed = try? await IntegrationOverviewRepository(api: api).listedConnections()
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

    /// #317: every monitor whose own app writes to Apple Health works.
    /// One calm row; the three steps are on the page it opens.
    private var vendorMonitorCard: some View {
        HLCard {
            HLSettingsActionRow(
                icon: "heart.text.square",
                title: "devices.vendorApp.row.title",
                subtitle: "devices.vendorApp.row.subtitle",
                presents: .push,
                // A value, so the page survives the privacy shield.
                value: SettingsRoute.vendorMonitor
            )
            .accessibilityIdentifier("settings.integrations.vendorMonitorRow")
        }
    }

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

    /// WHOOP is connected when the credentials are configured AND the OAuth
    /// link is live — mirrors `WhoopIntegrationStore.stage == .connected`.
    private var whoopConnected: Bool? {
        IntegrationConnectedState.whoop(whoop.status)
    }

    // MARK: - Services

    /// The sources every server with an app has. Google Health, Garmin and
    /// Dawarich have a row only where the server lists them.
    private static let alwaysThere: [ConnectionProvider] = [.withings, .oura, .polar, .fitbit, .strava, .nightscout]

    /// **One list instead of seven cards**: a row per source with its name,
    /// its state as text and the chevron.
    private var servicesCard: some View {
        HLCard("settings.integrations.services") {
            ForEach(IntegrationRoute.allCases, id: \.self) { route in
                if let provider = route.provider {
                    connectionRow(provider, route: route)
                } else {
                    serviceRow("WHOOP", key: "whoop", route: route) {
                        connectedPill(isConnected: whoopConnected, health: whoop.status?.health, failed: whoop.error != nil)
                    }
                }
            }
        }
    }

    /// After the turndown the Fitbit row says so; an account that never had
    /// it is not offered the row. From server 1.48.0 the removal note below
    /// takes its place where the server asks for it.
    @ViewBuilder
    private func connectionRow(_ provider: ConnectionProvider, route: IntegrationRoute) -> some View {
        let store = connections[provider]
        if Self.alwaysThere.contains(provider) {
            if store.isOffered {
                serviceRow(provider.displayName, key: provider.rawValue, route: route) {
                    ConnectionPill(store: store, form: .text)
                }
            }
        } else if let entry = listed?.entry(provider) {
            serviceRow(provider.displayName, key: provider.rawValue, route: route) {
                connectedPill(isConnected: entry.connected, health: entry.health)
            }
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

    /// One provider: chip, name, status pill, chevron into its detail screen.
    /// Pushed as a value (``IntegrationRoute``), resolved by
    /// ``IntegrationRouteDestination`` on the More stack, so the provider page
    /// comes back after the privacy shield.
    private func serviceRow(
        _ name: String,
        key: String,
        route: IntegrationRoute,
        @ViewBuilder pill: () -> some View
    ) -> some View {
        HLSettingsActionRow(
            icon: IntegrationOverviewPresentation.icon(key),
            title: LocalizedStringKey(name),
            presents: .push,
            value: SettingsRoute.integration(route),
            trailing: pill
        )
        .accessibilityIdentifier("settings.integrations.\(key)Row")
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
        if let provider = route.provider {
            ConnectionScreen(provider: provider)
        } else {
            WhoopIntegrationScreen()
        }
    }
}
