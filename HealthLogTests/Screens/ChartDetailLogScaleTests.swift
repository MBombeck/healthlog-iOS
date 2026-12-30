import Foundation
@testable import HealthLog
import Testing

private typealias Measurement = HealthLog.Measurement

/// Log-domain clamp pin — the log-scale toggle is undefined for non-positive
/// values; MetricChartMath.logDomain must always return a valid positive
/// range so the chart never trips an internal assertion when the user toggles.
@Suite("MetricChartMath.logDomain — log-scale safety clamp")
struct LogDomainTests {
    @Test("Positive-only series widens by ±5% padding")
    func paddedPositiveRange() {
        let points = [
            SeriesPoint(id: "a", at: .distantPast, value: 100, secondary: nil),
            SeriesPoint(id: "b", at: .distantPast, value: 200, secondary: nil)
        ]
        let d = MetricChartMath.logDomain(for: points)
        #expect(d.lowerBound < 100)
        #expect(d.upperBound > 200)
        #expect(d.lowerBound > 0)
    }

    @Test("All-zero series falls back to safe positive stub")
    func zeroSeriesStub() {
        let points = [SeriesPoint(id: "a", at: .distantPast, value: 0, secondary: nil)]
        let d = MetricChartMath.logDomain(for: points)
        #expect(d.lowerBound > 0)
        #expect(d.upperBound > d.lowerBound)
    }

    @Test("Empty series falls back to safe positive stub")
    func emptySeriesStub() {
        let d = MetricChartMath.logDomain(for: [])
        #expect(d.lowerBound > 0)
        #expect(d.upperBound > d.lowerBound)
    }

    @Test("BP secondary value is folded into the domain")
    func bpDomainIncludesDiastolic() {
        let points = [
            SeriesPoint(id: "a", at: .distantPast, value: 120, secondary: 60)
        ]
        let d = MetricChartMath.logDomain(for: points)
        // Diastolic 60 must contribute to the lower bound.
        #expect(d.lowerBound < 60)
    }
}

/// Pin the useLogScale state machine — this is just a Bool toggle today,
/// but a regression that resets it on range change would be subtle and
/// hard to spot. The store change should not bump queryKey.
@MainActor
@Suite("ChartDetailStore.useLogScale — state machine")
struct LogScaleStateTests {
    private func makeStore() async throws -> ChartDetailStore {
        let api = StubAPIClient()
        let outbox = try OutboxQueue(inMemory: true)
        let repo = MeasurementsRepository(api: api, outbox: outbox)
        let insights = MetricInsightsRepository(api: api)
        return ChartDetailStore(kind: .weight, measurementsRepo: repo, insightsRepo: insights)
    }

    @Test("useLogScale defaults to false")
    func defaultLinear() async throws {
        let store = try await makeStore()
        #expect(store.useLogScale == false)
    }

    @Test("Toggling useLogScale does not bump queryKey (UI-only state)")
    func logScaleDoesNotRefetch() async throws {
        let store = try await makeStore()
        let initialKey = store.queryKey
        store.useLogScale = true
        #expect(store.queryKey == initialKey, "queryKey must remain stable — log toggle is render-only")
    }

    @Test("Range change DOES bump queryKey")
    func rangeChangeRefetches() async throws {
        let store = try await makeStore()
        let initialKey = store.queryKey
        store.range = .year
        #expect(store.queryKey != initialKey, "queryKey must move when range changes")
    }
}
