import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The metric page reads a value as finely as the start page does, and a
/// change is converted like a change.
///
/// Waist to height 0.54 stood on the tile and 0.5 on the page it opens, on
/// either side of the 0.5 cut-off. And the year-ago line sent a difference of
/// 0.1 °C through the conversion of a temperature: "+32.2 °F".
@Suite("Metric pages: decimals of the kind, changes without an offset", .mockURLSession)
@MainActor
struct MetricDetailPrecisionTests {
    private static let imperial = UnitPreferences(weight: .lb, glucose: .mgdL, system: .imperial)

    private func makeStore(kind: MetricKind) throws -> ChartDetailStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.5.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try ChartDetailStore(
            kind: kind,
            measurementsRepo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
            insightsRepo: MetricInsightsRepository(api: api)
        )
    }

    private func number(_ value: Double, _ digits: ClosedRange<Int>) -> String {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    @Test("Every kind the tile shows with two decimals keeps them on its page")
    func twoDecimalKinds() {
        let kinds = MetricKind.allCases.filter { $0.descriptor.formatStyle == .decimal2 }
        #expect(kinds.contains(.waistToHeight))
        for kind in kinds {
            let tile = MetricValueFormatter.styled(1.24, style: .decimal2)
            #expect(MetricValueFormatter.formatScalar(1.24, kind: kind, units: .standard) == tile, "\(kind)")
            let row = StatsRow(
                stats: SeriesStats(mean: 1.24, min: 1.24, max: 1.24, stdDev: 0, count: 1),
                median: 1.24, unit: "", kind: kind
            )
            #expect(row.cells.allSatisfy { $0.value == tile }, "\(kind)")
            #expect(UnitPreferences.standard.detailFractionDigits(for: kind) == 0 ... 2, "\(kind)")
        }
    }

    @Test("Every other kind keeps at most one decimal")
    func oneDecimalKinds() {
        for kind in MetricKind.allCases where kind.descriptor.formatStyle != .decimal2 && kind.unitFamily == nil {
            #expect(MetricValueFormatter.formatScalar(61.44, kind: kind, units: .standard) == number(61.44, 0 ... 1), "\(kind)")
        }
    }

    @Test("A change is as fine as its value: metres per second two decimals, miles per hour one")
    func changesFollowTheUnit() throws {
        let metric = UnitPreferences.standard.detailFractionDigits(for: .walkingSpeed)
        #expect(HeroDeltaChip.label(delta: 0.04, unit: "m/s", kind: .walkingSpeed, fractionDigits: metric).hasPrefix(number(0.04, 2 ... 2)))
        #expect(Self.imperial.detailFractionDigits(for: .walkingSpeed) == 0 ... 1)
        #expect(UnitPreferences.standard.detailFractionDigits(for: .bloodPressure) == 0 ... 1)
        let shown = try #require(MetricRangeDelta.resolve(serverDelta: 0.04, unit: "", sentiment: .neutral, fractionDigits: 0 ... 2))
        #expect(shown.deltaText == "+" + number(0.04, 2 ... 2))
        #expect(shown.symbol == "arrow.up")
    }

    @Test("The year-ago line converts its change without the Fahrenheit offset", arguments: [0.1, -0.1])
    func yearAgoTemperature(change: Double) throws {
        let store = try makeStore(kind: .bodyTemperature)
        store.metricSummary = MetricSummary(latest: nil, avg30: 36.5 + change, avg30LastYear: 36.5)
        let line = try #require(store.yearComparison(units: Self.imperial))
        #expect(abs(line.baseline - 97.7) < 0.0001)
        let delta = try #require(line.delta)
        #expect(abs(delta - change * 1.8) < 0.0001)
        #expect(line.unit == "°F")
    }

    @Test("A canonical difference equals the difference of the converted values, for every converted kind")
    func summaryDeltaIsADifference() throws {
        let units = UnitPreferences(weight: .lb, bloodPressure: .kPa, glucose: .mmolL, system: .imperial)
        for kind in MetricKind.allCases where kind.unitFamily != nil {
            let store = try makeStore(kind: kind)
            let between = store.convertSummaryValue(41, units: units) - store.convertSummaryValue(38, units: units)
            #expect(abs(store.convertSummaryDelta(3, units: units) - between) < 0.0001, "\(kind)")
            #expect(store.convertSummaryDelta(0, units: units) == 0, "\(kind)")
        }
    }
}
