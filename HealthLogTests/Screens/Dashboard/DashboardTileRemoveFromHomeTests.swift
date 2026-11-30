import Foundation
@testable import HealthLog
import Testing

/// "Remove from Home" on a Dashboard tile has to remove the tile that was
/// pressed. On accounts with resting heart rate the pulse slot shows the
/// resting tile (``DashboardPulseTileSource``), so the row that owns the slot
/// and the kind the tile shows are two different things.
@Suite("Dashboard tile — Remove from Home removes the pressed tile")
@MainActor
struct DashboardTileRemoveFromHomeTests {
    private func metric(_ kind: MetricKind, latest: Double) -> DashboardMetric {
        DashboardMetric(
            id: kind.rawValue,
            kind: kind,
            title: kind.rawValue,
            latestValue: latest,
            secondaryValue: nil,
            unit: "bpm",
            trend: .flat,
            sparkline: [latest - 1, latest + 1, latest],
            updatedAt: nil
        )
    }

    private var metrics: [DashboardMetric] {
        [metric(.weight, latest: 72), metric(.pulse, latest: 80), metric(.restingHeartRate, latest: 61)]
    }

    private var restingDigest: ComprehensiveDigest {
        ComprehensiveDigest(summaries: ["RESTING_HEART_RATE": MetricSummary(count: 3, avg7: 61, avg30: 62)])
    }

    private typealias StubAPI = DashboardLayoutStoreTests.LayoutStubAPI

    private func shown(_ layoutStore: DashboardLayoutStore, api: StubAPI) -> [DashboardPulseTileSource.Slot] {
        DashboardMetricOrdering.orderedSlots(
            metrics,
            digest: restingDigest,
            store: DashboardStore(repo: DashboardRepository(api: api)),
            layoutStore: layoutStore,
            container: nil
        )
    }

    /// What the tile's context menu does with the tile under the finger.
    private func removeFromHome(
        _ slot: DashboardPulseTileSource.Slot,
        _ layoutStore: DashboardLayoutStore
    ) async throws -> Bool {
        let widgetIds = PinToHomeContextMenu.widgetIds(kind: slot.layoutKind, shownKind: slot.metric.kind)
        try #require(!widgetIds.isEmpty)
        return await layoutStore.setPinned(forIds: widgetIds, pinned: false)
    }

    private func loadedStore(_ api: StubAPI) async -> DashboardLayoutStore {
        let layoutStore = DashboardLayoutStore(repo: DashboardRepository(api: api), swr: nil)
        await layoutStore.load()
        return layoutStore
    }

    @Test("the pulse slot showing resting heart rate disappears and stays gone after a re-read")
    func removingThePulseSlotRemovesIt() async throws {
        let api = StubAPI(initial: .default)
        let layoutStore = await loadedStore(api)

        let before = shown(layoutStore, api: api)
        #expect(before.map(\.metric.kind) == [.weight, .restingHeartRate])

        #expect(try await removeFromHome(#require(before.last), layoutStore))
        #expect(shown(layoutStore, api: api).map(\.metric.kind) == [.weight])

        // Restart: a fresh store reads what the server stored.
        let stored = try #require(await api.lastPutPayload)
        await api.setGetResponse(stored)
        let relaunched = await loadedStore(api)
        #expect(shown(relaunched, api: api).map(\.metric.kind) == [.weight])
    }

    @Test("update path: an account whose resting row an earlier build hid can still remove the tile")
    func removingAfterTheOldBuildHidTheRestingRow() async throws {
        // Builds up to 322 hid the resting row when the pulse slot was removed,
        // and the tile stayed. That stored layout is the starting point here.
        let stored = DashboardWidgetLayout.default.settingTileVisible(
            forId: DashboardWidgetId.restingHeartRate,
            visible: false,
            moveToTailWhenShowing: false
        )
        let api = StubAPI(initial: stored)
        let layoutStore = await loadedStore(api)

        let before = shown(layoutStore, api: api)
        #expect(before.map(\.metric.kind) == [.weight, .restingHeartRate])

        #expect(try await removeFromHome(#require(before.last), layoutStore))
        #expect(shown(layoutStore, api: api).map(\.metric.kind) == [.weight])
    }

    @Test("a save the server refuses is reported as not done, and the tile stays")
    func refusedSaveIsNotReportedAsDone() async throws {
        let api = StubAPI(initial: .default)
        let layoutStore = await loadedStore(api)
        await api.setPutResult(.server(status: 500, code: "boom", message: "server explosion"))

        let before = shown(layoutStore, api: api)
        #expect(try await removeFromHome(#require(before.last), layoutStore) == false)
        #expect(shown(layoutStore, api: api).map(\.metric.kind) == [.weight, .restingHeartRate])
        #expect(layoutStore.error != nil)
    }
}
