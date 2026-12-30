import Foundation
@testable import HealthLog
import Testing

/// #294: "Last measurement" names an origin only for a reading that is
/// stored. A day total, the derived BMI and a point of the curve carry a
/// placeholder source, which would read as "Apple Health" or "Manual".
@MainActor
@Suite("Chart detail: the reading behind the headline (#294)")
struct ChartDetailHeadlineReadingTests {
    private let at = Date(timeIntervalSince1970: 1_796_000_000)

    private func store(
        _ kind: MetricKind,
        raw id: String?,
        source: MeasurementSource = .withings,
        fromSeries: Bool = false
    ) throws -> ChartDetailStore {
        let api = StubAPIClient()
        let store = try ChartDetailStore(
            kind: kind,
            measurementsRepo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
            insightsRepo: MetricInsightsRepository(api: api)
        )
        store.latestRawMeasurement = id.map {
            HealthLog.Measurement(id: $0, kind: kind, recordedAt: at, value: .scalar(72), source: source)
        }
        store.latestRawIsInSeriesUnit = fromSeries
        return store
    }

    @Test("a stored reading is the headline's reading")
    func stored() throws {
        let weight = try store(.weight, raw: "cm1")
        #expect(weight.headlineReading?.id == "cm1")
        #expect(weight.latestPoint?.at == weight.headlineReading?.recordedAt)
        #expect(try store(.weight, raw: nil).headlineReading == nil)
    }

    @Test("a night is a summary with a source of its own")
    func night() throws {
        #expect(try store(.sleep, raw: "sleep:2026-12-03", source: .appleHealth).headlineReading?.source == .appleHealth)
    }

    @Test("a placeholder source is never named", arguments: [
        (MetricKind.steps, "cm1", false), // the day total of the phone, not the stored row
        (.bmi, "cm1", false), // computed from weight and height
        (.activeEnergy, "day:ACTIVE_ENERGY_BURNED:2026-12-03", false),
        (.pulse, "hour:2026-12-03T06:00:00Z", false),
        (.weight, "cm1", true), // rebuilt from the curve after the readings failed
        (.sleep, "sleep:2026-12-03", true)
    ])
    func placeholder(kind: MetricKind, id: String, fromSeries: Bool) throws {
        #expect(try store(kind, raw: id, source: .manual, fromSeries: fromSeries).headlineReading == nil)
    }

    @Test("the rows rebuilt from a curve are the ones the flag keeps out")
    func rebuiltFromCurve() throws {
        let points = [SeriesPoint(id: "p1", at: at, value: 72, secondary: nil)]
        let row = try #require(ChartDetailStore.measurementsFromSeriesPoints(points, kind: .weight).first)
        #expect(row.source == .manual, "the placeholder this suite is about")
        #expect(!row.isSyntheticServerRow, "its id alone does not give it away")
    }
}
