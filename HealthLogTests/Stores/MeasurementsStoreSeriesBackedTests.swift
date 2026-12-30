import Foundation
@testable import HealthLog
import Testing

/// #378, #204: the steps of the widgets come from the day series, and
/// the series is read only while a widget shows them.
@Suite("MeasurementsStore: the day series for the widgets")
@MainActor
struct MeasurementsStoreSeriesBackedTests {
    private actor Reads {
        private(set) var series = 0
        func add() {
            series += 1
        }
    }

    private func makeStore(isShown: Bool, reads: Reads) async throws -> MeasurementsStore {
        let api = StubAPIClient()
        let repo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = MeasurementsStore(repo: repo)
        store.showsSeriesBacked = { isShown }
        let steps = MeasurementSeries(
            kind: .steps,
            points: (0 ..< 5).map { day in
                SeriesPoint(
                    id: "steps-day-\(day)",
                    at: Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86400),
                    value: 8000 + Double(day) * 500,
                    secondary: nil
                )
            },
            stats: SeriesStats(mean: 9000, min: 8000, max: 10000, stdDev: 700, count: 5)
        )
        await api.setHandler { request in
            if request is APIRequest<MeasurementSeries> {
                await reads.add()
                return steps
            }
            // The recent page of a person with many samples holds no steps.
            return MeasurementListWireResponse(measurements: [
                MeasurementWireDTO(id: "w-1", type: .weight, value: 72.5, measuredAt: Date(timeIntervalSince1970: 1_700_000_000))
            ])
        }
        return store
    }

    @Test("a placed widget gets the steps of the days, not of the recent page")
    func shownStepsAreRead() async throws {
        let reads = Reads()
        let store = try await makeStore(isShown: true, reads: reads)
        await store.load(limit: 400)
        await store.seriesHydrationTask?.value

        #expect(store.seriesBackedByKind[.steps]?.count == 5)
        #expect(store.seriesBackedByKind[.weight] == nil)
        #expect(await reads.series == 1)
    }

    @Test("without a widget nothing is asked")
    func nothingShownNothingRead() async throws {
        let reads = Reads()
        let store = try await makeStore(isShown: false, reads: reads)
        await store.load(limit: 400)
        await store.seriesHydrationTask?.value

        #expect(store.seriesBackedByKind.isEmpty)
        #expect(await reads.series == 0)
    }

    @Test("signing out drops the steps")
    func signOutDropsTheSteps() async throws {
        let store = try await makeStore(isShown: true, reads: Reads())
        await store.load(limit: 400)
        await store.seriesHydrationTask?.value
        #expect(store.seriesBackedByKind[.steps]?.isEmpty == false)

        store.clearOnLogout()
        #expect(store.seriesBackedByKind.isEmpty)
    }

    @Test("the teardown waits for the read")
    func teardownDrains() async throws {
        let store = try await makeStore(isShown: true, reads: Reads())
        let probe = ParkedAuthenticatedWorkProbe()
        store.seriesHydrationTask = Task { await probe.run() }
        await store.cancelAndDrainAuthenticatedWork()
        #expect(probe.isFinished)
    }
}
