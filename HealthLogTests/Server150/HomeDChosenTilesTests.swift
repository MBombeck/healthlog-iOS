import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Home D shows the tiles the person chose on the web, all of them.**
///
/// Alex's account (1 Dec 2026, server 1.49.1 nightly on the 1.50 code): the
/// layout switches on the tiles Blood pressure, Pulse, Mood and Sleep; with
/// resting heart rate on record the web's pulse tile reads "Ruhepuls". The
/// web showed Blutdruck, Ruhepuls, Schlaf, Stimmung; the app showed two
/// tiles, "Blutdruck" and "Puls":
///
/// - Home D cut the row at its capacity (two on a phone) and, without
///   "All values" there, never showed the rest.
/// - Every summary the server sent again replaced the one with the
///   placeholder tiles, so the resting placeholder the pulse slot shows was
///   gone until the next tile-state pass, and the slot fell back to "Pulse".
@MainActor
@Suite("Home D: the chosen tiles, in the web's order and with its titles", .serialized)
struct HomeDChosenTilesTests {
    /// The tile rows of the stored layout as `GET /api/dashboard/widgets`
    /// answers them for Alex's account (abridged to the rows that decide
    /// the row: the four switched-on tiles, their neighbours that stay off,
    /// and switched-on rows the app has no tile for).
    static let layoutJSON = """
    {
      "version": 1,
      "widgets": [
        { "id": "waterIntake", "order": 0, "visible": false, "tileVisible": false },
        { "id": "medications", "order": 1, "visible": false, "tileVisible": false },
        { "id": "weight", "order": 2, "visible": true, "tileVisible": false },
        { "id": "bp", "order": 3, "visible": true, "tileVisible": true },
        { "id": "pulse", "order": 4, "visible": true, "tileVisible": true },
        { "id": "mood", "order": 5, "visible": true, "tileVisible": true },
        { "id": "bodyFat", "order": 6, "visible": true, "tileVisible": false },
        { "id": "steps", "order": 8, "visible": false, "tileVisible": false },
        { "id": "sleep", "order": 14, "visible": true, "tileVisible": true },
        { "id": "cardioRecovery", "order": 16, "visible": false, "tileVisible": true },
        { "id": "walkingSteadiness", "order": 23, "visible": false, "tileVisible": true },
        { "id": "restingHeartRate", "order": 29, "visible": false, "tileVisible": true }
      ],
      "updatedAt": "2026-11-30T21:14:00.000Z"
    }
    """

    /// `tiles.order` of the snapshot: the server's row order.
    static let tileOrder = ["bp", "pulse", "sleep", "mood", "cardioRecovery", "walkingSteadiness", "restingHeartRate"]

    // MARK: - Fixtures

    actor StubAPI: APIClientProtocol {
        let layout: DashboardWidgetLayout
        var summaryResponse: DashboardSummary

        init(layout: DashboardWidgetLayout, summary: DashboardSummary) {
            self.layout = layout
            summaryResponse = summary
        }

        func setSummary(_ value: DashboardSummary) {
            summaryResponse = value
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            switch request.path {
            case "/api/dashboard/widgets":
                guard let typed = layout as? T else { throw HLError.unknown("type mismatch layout") }
                return typed
            case "/api/dashboard/summary":
                guard let typed = summaryResponse as? T else { throw HLError.unknown("type mismatch summary") }
                return typed
            default:
                throw HLError.unknown("unexpected path \(request.path)")
            }
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not used")
        }
    }

    private static func metric(_ kind: MetricKind, latest: Double) -> DashboardMetric {
        DashboardMetric(
            id: kind.rawValue,
            kind: kind,
            title: kind.descriptor.title.key,
            latestValue: latest,
            secondaryValue: nil,
            unit: String(localized: kind.descriptor.unitLabel),
            trend: .flat,
            sparkline: [1, 2, 3],
            updatedAt: nil
        )
    }

    /// What `/api/dashboard/summary` sends: no resting card, the server has
    /// no such kind; the app builds the resting tile from the layout.
    static func serverSummary(pulse: Double = 74) -> DashboardSummary {
        DashboardSummary(
            greeting: Greeting(salutation: "Hi", date: Date(timeIntervalSince1970: 1_764_547_200)),
            compliance: ComplianceSnapshot(scheduledToday: 0, takenToday: 0),
            highlightInsight: nil,
            metrics: [
                metric(.bloodPressure, latest: 128),
                metric(.pulse, latest: pulse),
                metric(.sleep, latest: 7.2),
                metric(.mood, latest: 4)
            ],
            lastUpdated: nil
        )
    }

    static func digest(restingCount: Int) -> ComprehensiveDigest {
        ComprehensiveDigest(summaries: [
            "PULSE": MetricSummary(count: 2544, avg7: 78, avg30: 77),
            "RESTING_HEART_RATE": MetricSummary(count: restingCount, avg7: 58, avg30: 59)
        ])
    }

    private static var restingReady: MetricDataState {
        let sample = HealthLog.Measurement(
            id: "rhr-1",
            kind: .restingHeartRate,
            recordedAt: .now,
            value: .scalar(58),
            source: .manual
        )
        return .ready(latest: sample, samples: [sample])
    }

    private static func layout() throws -> DashboardWidgetLayout {
        try JSONDecoder.hlDefault.decode(DashboardWidgetLayout.self, from: Data(layoutJSON.utf8))
    }

    struct Stores {
        let store: DashboardStore
        let layoutStore: DashboardLayoutStore
        let api: StubAPI
    }

    /// The stores as the app holds them after reading Alex's layout and
    /// summary. The one-time defaults migration is marked done, as on every
    /// device that has run the app before: the stored layout is read verbatim.
    private static func loadedStores(
        summary: DashboardSummary = serverSummary()
    ) async throws -> Stores {
        let api = try StubAPI(layout: layout(), summary: summary)
        let repo = DashboardRepository(api: api)
        let layoutStore = DashboardLayoutStore(repo: repo, swr: nil)
        let key = DashboardLayoutStore.defaultsMigrationKey
        let prior = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        await layoutStore.load()
        if let prior { UserDefaults.standard.set(prior, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        let store = DashboardStore(repo: repo)
        await store.load()
        store.synthesiseMissingTiles(layout: layoutStore.layout)
        store.metricStates[.restingHeartRate] = restingReady
        return Stores(store: store, layoutStore: layoutStore, api: api)
    }

    /// The tiles Home D draws on a phone (capacity two), as the metrics host
    /// orders and cuts them.
    private static func homeDTiles(
        store: DashboardStore,
        layoutStore: DashboardLayoutStore,
        digest: ComprehensiveDigest?,
        tileOrder: [String]?,
        capacity: Int = 2
    ) -> [DashboardPulseTileSource.Slot] {
        let slots = DashboardTileRow.ordered(
            DashboardMetricOrdering.orderedSlots(
                store.summary?.metrics ?? [],
                digest: digest,
                store: store,
                layoutStore: layoutStore,
                container: nil
            ),
            widgetId: { DashboardWidgetId.id(forMetricKind: $0.layoutKind) },
            serverOrder: tileOrder,
            pinnedIds: layoutStore.layout.rowPinnedIds
        )
        return DashboardTileRow.shownTiles(
            slots,
            shape: DashboardTileRow.shape(hasServerOrder: tileOrder != nil, homeD: true),
            capacity: capacity,
            expanded: false
        )
    }

    private static func germanTitle(_ kind: MetricKind) throws -> String {
        let bundle = try #require(
            Bundle(for: DashboardStore.self).path(forResource: "de", ofType: "lproj").flatMap(Bundle.init(path:))
        )
        return bundle.localizedString(forKey: kind.descriptor.shortTitle.key, value: nil, table: "Localizable")
    }

    // MARK: - The row

    @Test("four chosen tiles on a phone: all four stand, in the server's order, none cut at the row's two")
    func allFourTilesInServerOrder() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore) = (stores.store, stores.layoutStore)
        let tiles = Self.homeDTiles(
            store: store,
            layoutStore: layoutStore,
            digest: Self.digest(restingCount: 188),
            tileOrder: Self.tileOrder
        )
        #expect(tiles.map(\.layoutKind) == [.bloodPressure, .pulse, .sleep, .mood])
        #expect(tiles.map(\.metric.kind) == [.bloodPressure, .restingHeartRate, .sleep, .mood])
        #expect(
            DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 2, shownCount: tiles.count, expanded: false) == 2,
            "Two columns on the phone: the four tiles wrap into a second row."
        )
    }

    @Test("the titles are the web's: Blutdruck, Ruhepuls, Schlaf, Stimmung")
    func germanTitlesMatchTheWeb() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore) = (stores.store, stores.layoutStore)
        let tiles = Self.homeDTiles(
            store: store,
            layoutStore: layoutStore,
            digest: Self.digest(restingCount: 188),
            tileOrder: Self.tileOrder
        )
        let titles = try tiles.map { try Self.germanTitle($0.metric.kind) }
        #expect(titles == ["Blutdruck", "Ruhepuls", "Schlaf", "Stimmung"])
    }

    @Test("without `tiles.order` the saved order holds and every chosen tile still stands")
    func savedOrderWithoutServerOrder() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore) = (stores.store, stores.layoutStore)
        let tiles = Self.homeDTiles(
            store: store,
            layoutStore: layoutStore,
            digest: Self.digest(restingCount: 188),
            tileOrder: nil
        )
        #expect(tiles.map(\.metric.kind) == [.bloodPressure, .restingHeartRate, .mood, .sleep])
    }

    @Test("a wide window shows the four in one row of four columns, as the web's wide strip")
    func wideWindowOneRow() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore) = (stores.store, stores.layoutStore)
        let tiles = Self.homeDTiles(
            store: store,
            layoutStore: layoutStore,
            digest: Self.digest(restingCount: 188),
            tileOrder: Self.tileOrder,
            capacity: 6
        )
        #expect(tiles.count == 4)
        #expect(DashboardTileRow.gridColumns(shape: .rowAndCharts, capacity: 6, shownCount: tiles.count, expanded: false) == 4)
    }

    @Test("the plain row (server 1.50 without Home D) still stops at its capacity")
    func plainRowStillCuts() {
        let items = Array(1 ... 4)
        #expect(DashboardTileRow.shownTiles(items, shape: .row, capacity: 2, expanded: false) == [1, 2])
        #expect(DashboardTileRow.shownTiles(items, shape: .row, capacity: 2, expanded: true) == items)
        #expect(DashboardTileRow.shownTiles(items, shape: .rowAndCharts, capacity: 2, expanded: false) == items)
        #expect(DashboardTileRow.shownTiles(items, shape: .everyTile, capacity: 2, expanded: false) == items)
    }

    // MARK: - The resting tile across a revalidation

    @Test("a summary the server sends again keeps the resting placeholder, so the slot stays Ruhepuls")
    func revalidationKeepsRestingTile() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore, api) = (stores.store, stores.layoutStore, stores.api)
        #expect(store.summary?.metrics.contains { $0.kind == .restingHeartRate } == true)

        // A dose marked, the app back in front: the summary is read again,
        // with a new pulse figure, and no tile-state pass follows.
        await api.setSummary(Self.serverSummary(pulse: 76))
        await store.refresh(force: true)

        #expect(store.summary?.metrics.first { $0.kind == .pulse }?.latestValue == 76, "The new summary landed.")
        #expect(store.summary?.metrics.contains { $0.kind == .restingHeartRate } == true)
        let tiles = Self.homeDTiles(
            store: store,
            layoutStore: layoutStore,
            digest: Self.digest(restingCount: 188),
            tileOrder: Self.tileOrder
        )
        #expect(tiles.map(\.metric.kind) == [.bloodPressure, .restingHeartRate, .sleep, .mood])
        #expect(try Self.germanTitle(tiles[1].metric.kind) == "Ruhepuls")
    }

    @Test("a placeholder's hydrated course survives the revalidation")
    func revalidationKeepsHydratedPlaceholder() async throws {
        let stores = try await Self.loadedStores()
        let (store, api) = (stores.store, stores.api)
        let sample = HealthLog.Measurement(
            id: "rhr-2", kind: .restingHeartRate, recordedAt: .now, value: .scalar(57), source: .manual
        )
        store.hydrateSparkline(for: .restingHeartRate, from: [sample, sample])
        let hydrated = store.summary?.metrics.first { $0.kind == .restingHeartRate }?.sparkline
        #expect(hydrated?.isEmpty == false)

        await api.setSummary(Self.serverSummary(pulse: 77))
        await store.refresh(force: true)

        #expect(store.summary?.metrics.first { $0.kind == .restingHeartRate }?.sparkline == hydrated)
    }

    @Test("an identical summary sent again changes nothing")
    func identicalRevalidationIsQuiet() async throws {
        let store = try await Self.loadedStores().store
        let before = store.summary
        await store.refresh(force: true)
        #expect(store.summary == before)
    }

    @Test("logging out forgets the layout the placeholders came from")
    func logoutForgetsSynthesisLayout() async throws {
        let store = try await Self.loadedStores().store
        store.clearOnLogout()
        await store.load()
        #expect(store.summary?.metrics.contains { $0.kind == .restingHeartRate } == false)
    }

    // MARK: - The pulse slot's name without the digest

    @Test("without the digest a resting series with readings still names the slot Ruhepuls")
    func restingStateStandsInForMissingDigest() async throws {
        let stores = try await Self.loadedStores()
        let (store, layoutStore) = (stores.store, stores.layoutStore)
        let tiles = Self.homeDTiles(store: store, layoutStore: layoutStore, digest: nil, tileOrder: Self.tileOrder)
        #expect(tiles.map(\.metric.kind) == [.bloodPressure, .restingHeartRate, .sleep, .mood])
    }

    @Test("a digest that is there decides alone, as on the web")
    func digestDecidesWhenPresent() {
        #expect(DashboardPulseTileSource.hasRestingData(nil, restingState: Self.restingReady))
        #expect(!DashboardPulseTileSource.hasRestingData(nil, restingState: .empty(reason: .noData)))
        #expect(!DashboardPulseTileSource.hasRestingData(nil, restingState: nil))
        #expect(!DashboardPulseTileSource.hasRestingData(Self.digest(restingCount: 0), restingState: Self.restingReady))
        #expect(DashboardPulseTileSource.hasRestingData(Self.digest(restingCount: 3), restingState: nil))
    }
}
