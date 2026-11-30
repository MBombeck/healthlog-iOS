import Accessibility
import Foundation
@testable import HealthLog
import Testing

/// Bughunt 5, charts (M9, N1, N5, N6, N7).
@Suite("Chart fixes")
@MainActor
struct ChartFixTests {
    @Test("M9: the window's glucose minimum, BP low or pulse high is no personal best")
    func noStarOnWindowExtremes() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let points = [54.0, 110, 180].enumerated().map { n, value in
            SeriesPoint(id: "\(n)", at: base.addingTimeInterval(Double(n) * 3600), value: value, secondary: nil)
        }
        for kind in [MetricKind.glucose, .bloodPressure, .pulse, .restingHeartRate] {
            for point in points {
                #expect(!ChartCard.marksPersonalRecord(point, in: points, kind: kind))
            }
        }
    }

    @Test("N1: a sleep goal of 7 to 9 hours stays on the axis over nights of 4,6 to 5,8")
    func sleepAxisTakesGoal() {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let points = [4.6, 5.8].enumerated().map { n, value in
            SeriesPoint(id: "\(n)", at: base.addingTimeInterval(Double(n) * 86400), value: value, secondary: nil)
        }
        let references = [
            SeriesReferenceLine(value: 7, kind: .lower, source: .personal, label: "goal low"),
            SeriesReferenceLine(value: 9, kind: .upper, source: .personal, label: "goal high")
        ]
        let domain = MetricChartScale.valueDomain(points: points, references: references, kind: .sleep, unit: "h", useLog: false)
        #expect(domain.upperBound >= 9)
        #expect(domain.lowerBound <= 4.6)
    }

    @Test("N5: the audio graph keeps the decimal and spans the diastolic of a blood pressure")
    func audioGraphKeepsDecimals() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let glucose = MeasurementSeries(
            kind: .glucose,
            points: [3.9, 13.8].enumerated().map { n, value in
                SeriesPoint(id: "\(n)", at: base.addingTimeInterval(Double(n) * 3600), value: value, secondary: nil)
            },
            stats: SeriesStats(mean: 8.85, min: 3.9, max: 13.8, stdDev: 0, count: 2)
        )
        let descriptor = ChartsAccessibility.makeDescriptor(for: glucose, kind: .glucose, unit: "mmol/L")
        let yAxis = try #require(descriptor.yAxis)
        #expect(yAxis.valueDescriptionProvider(3.9) == HLValueFormat.number(3.9, fractionDigits: 0 ... 1))
        #expect(yAxis.valueDescriptionProvider(3.9) != "3")
        #expect(ChartsAccessibility.chartSummary(for: glucose.stats, unit: "mmol/L")
            .contains(HLValueFormat.number(3.9, fractionDigits: 0 ... 1)))

        let bp = MeasurementSeries(
            kind: .bloodPressure,
            points: [SeriesPoint(id: "a", at: base, value: 130, secondary: 75)],
            stats: SeriesStats(mean: 130, min: 130, max: 130, stdDev: 0, count: 1)
        )
        #expect(ChartsAccessibility.yRange(for: bp).lowerBound == 75)
    }

    @Test("N6: a day or week mean shows its date with Ø and no time, a reading keeps its time")
    func meanCalloutHasNoTime() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let time = HLTimeFormat.time(at)
        for id in ["agg-w-1800000000", "agg-d-1800000000", "day:2027-01-15"] {
            let title = HLSeriesPointCallout.title(for: SeriesPoint(id: id, at: at, value: 128, secondary: 82))
            #expect(title.hasPrefix("Ø "))
            #expect(!title.contains(time))
        }
        let reading = HLSeriesPointCallout.title(for: SeriesPoint(id: "m-1", at: at, value: 128, secondary: 82))
        #expect(reading.contains(time))
    }

    @Test("N7: in Auckland the basal temperature of 3 November stands on 3 November")
    func bbtDayInAuckland() throws {
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let date = try #require(CycleBBTChartModel.chartDate("2026-11-03", timeZone: auckland))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = auckland
        #expect(calendar.component(.day, from: date) == 3)
        #expect(calendar.component(.month, from: date) == 11)
    }
}
