import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The "Letzte Messung" card of the glucose page reads the latest raw row,
/// which is canonical mg/dL, under the unit of the series the server
/// converted (bughunt #2). An mmol/L account saw "99 mmol/L" for 99 mg/dL.
@Suite("Glucose latest reading in the series' unit", .serialized, .mockURLSession)
@MainActor
struct GlucoseLatestUnitTests {
    private let at = Date(timeIntervalSince1970: 1_780_000_000)

    private func makeStore(kind: MetricKind = .glucose, seriesUnit: String) throws -> ChartDetailStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.5.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let store = try ChartDetailStore(
            kind: kind,
            measurementsRepo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
            insightsRepo: MetricInsightsRepository(api: api),
            resolveLocale: { "de" }
        )
        let points = [5.2, 5.6].enumerated().map { index, value in
            SeriesPoint(id: "p\(index)", at: at.addingTimeInterval(Double(index - 2) * 86400), value: value, secondary: nil)
        }
        store.series = MeasurementSeries(
            kind: kind,
            points: points,
            stats: SeriesStats(mean: 5.4, min: 5.2, max: 5.6, stdDev: 0.2, count: 2),
            unit: seriesUnit
        )
        return store
    }

    private func raw(_ value: Double, kind: MetricKind = .glucose) -> HealthLog.Measurement {
        HealthLog.Measurement(id: "srv-1", kind: kind, recordedAt: at, value: .scalar(value), source: .manual)
    }

    @Test("A canonical 99 mg/dL row reads 5.5 on an mmol/L series")
    func mmolAccountConvertsRawRow() throws {
        let store = try makeStore(seriesUnit: "mmol/L")
        store.latestRawMeasurement = raw(99)
        let value = try #require(store.latestPoint?.value)
        #expect(abs(value - 99 / 18.0182) < 1e-9)
        let units = store.effectiveUnits(.standard)
        let text = MetricValueFormatter.formatScalar(value, kind: .glucose, units: units, glucose: .seriesPreConvertedGlucose)
        #expect(!text.hasPrefix("99"))
    }

    @Test("An mg/dL account keeps the raw value")
    func mgdlAccountPassesThrough() throws {
        let store = try makeStore(seriesUnit: "mg/dL")
        store.latestRawMeasurement = raw(99)
        #expect(store.latestPoint?.value == 99)
    }

    @Test("A row rebuilt from the series points is not converted twice")
    func seriesDerivedRowPassesThrough() throws {
        let store = try makeStore(seriesUnit: "mmol/L")
        store.latestRawMeasurement = raw(5.5)
        store.latestRawIsInSeriesUnit = true
        #expect(store.latestPoint?.value == 5.5)
    }

    @Test("Other families are never touched")
    func otherKindsPassThrough() {
        let point = SeriesPoint(id: "x", at: at, value: 72, secondary: nil)
        #expect(ChartDetailStore.inSeriesUnit(point, kind: .pulse, seriesUnit: "mmol/L").value == 72)
        #expect(ChartDetailStore.inSeriesUnit(point, kind: .glucose, seriesUnit: nil).value == 72)
    }
}
