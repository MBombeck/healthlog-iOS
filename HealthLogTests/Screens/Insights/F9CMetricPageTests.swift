import Foundation
@testable import HealthLog
import SwiftUI
import Testing

/// The metric page's head, bands and durations as pure rules.
@Suite("F9C metric page")
@MainActor
struct F9CMetricPageTests {
    // MARK: - Period summary

    @Test("the summary of a blood pressure writes the pair")
    func pressurePair() {
        let value = MetricPeriodSummary.Model.value(mean: 122.4, diastolicMean: 78.2, kind: .bloodPressure, units: .standard)
        #expect(value == "122/78")
    }

    @Test("the summary of sleep is hours and minutes")
    func sleepDuration() {
        let value = MetricPeriodSummary.Model.value(mean: 7.2, diastolicMean: nil, kind: .sleep, units: .standard)
        #expect(value == MetricDurationFormat.text(hours: 7.2))
    }

    @Test("the period names both ends and drops the year inside the current one")
    func periodWithinYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 17, hour: 12)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 17, hour: 12)))
        let text = MetricPeriodSummary.Model.period(start ... end, calendar: calendar, now: end)
        #expect(text.contains(start.formatted(.dateTime.day().month(.abbreviated))))
        #expect(text.contains(end.formatted(.dateTime.day().month(.abbreviated))))
        #expect(!text.contains("2026"))
    }

    @Test("a period across two years shows the years")
    func periodAcrossYears() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let start = try #require(calendar.date(from: DateComponents(year: 2025, month: 12, day: 1, hour: 12)))
        let end = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12)))
        let text = MetricPeriodSummary.Model.period(start ... end, calendar: calendar, now: end)
        #expect(text.contains("2025"))
        #expect(text.contains("2026"))
    }

    // MARK: - Chart height

    @Test(
        "the chart grows only where the page's column is wide",
        arguments: zip(
            [320, 440, 466, 540, 669, 744, 834, 1032, 1133, 1376] as [CGFloat],
            [false, false, false, false, false, true, true, true, true, true]
        )
    )
    func heightPerWindow(window: CGFloat, grows: Bool) {
        // The card spans the page's column.
        let card = HLPage<EmptyView>.contentWidth(containerWidth: window, width: .surface)
        let height = HLChartStyle.height(.main, visibleHeight: 1200, width: card)
        #expect(height == (grows ? HLChartStyle.mainMaximumHeight : HLChartStyle.heightRegular))
    }

    @Test("the threshold is the side-by-side width less the margins")
    func heightThreshold() {
        let edge = HLChartStyle.mainGrowthMinimumWidth
        #expect(edge == 704)
        #expect(HLChartStyle.height(.main, visibleHeight: 1200, width: edge - 1) == HLChartStyle.heightRegular)
        #expect(HLChartStyle.height(.main, visibleHeight: 1200, width: edge) == 360)
        // Never below the regular height.
        #expect(HLChartStyle.height(.main, visibleHeight: 300, width: 720) == HLChartStyle.heightRegular)
    }

    @Test(
        "the main chart keeps its height below 704 and takes 40 % above, up to 360, at every width of the plan",
        arguments: HLLayoutStageTests.widths
    )
    func mainHeightPerWidth(width: CGFloat) {
        let height = HLChartStyle.height(.main, visibleHeight: 1000, width: width)
        #expect(height == (width >= 704 ? 360 : 220))
        // Under the cap the share decides.
        #expect(HLChartStyle.height(.main, visibleHeight: 700, width: width) == (width >= 704 ? 280 : 220))
    }

    @Test("every other role has one height, whatever the page", arguments: HLLayoutStageTests.widths)
    func fixedRoles(width: CGFloat) {
        #expect(HLChartStyle.height(.side, visibleHeight: 1000, width: width) == 220)
        #expect(HLChartStyle.height(.line, visibleHeight: 1000, width: width) == 36)
        #expect(HLChartStyle.height(.course, visibleHeight: 1000, width: width) == 64)
        // A call without a page gives the same height.
        #expect(HLChartStyle.height(.side) == 220)
    }

    @Test("a main chart without a measured page keeps the regular height")
    func unmeasuredMain() {
        #expect(HLChartStyle.height(.main) == 220)
        #expect(HLChartStyle.height(.main, visibleHeight: .infinity, width: 1000) == 220)
    }

    // MARK: - Target band

    @Test("a lower and an upper line of one series make a band")
    func bandsFromLines() {
        let lines = [
            SeriesReferenceLine(value: 90, kind: .lower, source: .personal, appliesTo: .value, label: "low"),
            SeriesReferenceLine(value: 135, kind: .upper, source: .personal, appliesTo: .value, label: "high"),
            SeriesReferenceLine(value: 85, kind: .upper, source: .personal, appliesTo: .secondary, label: "dia")
        ]
        let bands = MetricTargetBand.bands(from: lines)
        #expect(bands == [MetricTargetBand(lower: 90, upper: 135, appliesTo: .value)])
    }

    @Test("crossed edges make no band")
    func crossedEdges() {
        let lines = [
            SeriesReferenceLine(value: 140, kind: .lower, source: .clinical, label: "low"),
            SeriesReferenceLine(value: 100, kind: .upper, source: .clinical, label: "high")
        ]
        #expect(MetricTargetBand.bands(from: lines).isEmpty)
    }

    @Test("spot measurements show their points, continuous ones a line")
    func measuredPoints() {
        #expect(MetricKind.bloodPressure.showsMeasuredPoints)
        #expect(MetricKind.glucose.showsMeasuredPoints)
        #expect(!MetricKind.weight.showsMeasuredPoints)
    }

    // MARK: - Durations

    @Test("a duration cell names hours and minutes in the head's words")
    func durationCell() {
        let german = Locale(identifier: "de_DE")
        #expect(MetricDurationFormat.cell(hours: 7.2167, locale: german) == "7 Std.\n13 Min.")
        #expect(MetricDurationFormat.cell(hours: 6.1, locale: german) == "6 Std.\n6 Min.")
        #expect(MetricDurationFormat.cell(hours: 8, locale: german) == "8 Std.")
        #expect(MetricDurationFormat.cell(64, kind: .pulse) == nil)
        #expect(MetricDurationFormat.cellUnit("h", kind: .sleep).isEmpty)
        #expect(MetricDurationFormat.cellUnit("kg", kind: .weight) == "kg")
    }

    @Test("the sleep axis spans whole hours, at least three")
    func hourDomain() {
        let domain = MetricDurationFormat.hourDomain(values: [6.8, 7.6])
        #expect(domain.upperBound - domain.lowerBound >= MetricDurationFormat.minimumHourSpan)
        #expect(domain.lowerBound == domain.lowerBound.rounded())
        #expect(domain.upperBound == domain.upperBound.rounded())
        #expect(domain.lowerBound <= 6.8)
        #expect(domain.upperBound >= 7.6)
        #expect(MetricDurationFormat.hourDomain(values: [0.5, 1]).lowerBound == 0)
        #expect(MetricDurationFormat.axisLabel(hours: 7) == "7")
    }

    // MARK: - Hero change

    @Test("a blood pressure change names the systolic value")
    func pressureChangeLabel() {
        let label = HeroDeltaChip.label(delta: 0.9, unit: "mmHg", kind: .bloodPressure)
        let plain = HeroDeltaChip.label(delta: 0.9, unit: "mmHg", kind: nil)
        #expect(label == String(localized: "chart.hero.change.systolic \(plain)"))
        #expect(label != plain)
        #expect(HeroDeltaChip.label(delta: -1, unit: "kg", kind: .weight).hasSuffix("kg"))
    }
}

/// The value axis keeps a calm series calm.
@Suite("F9C value axis span")
@MainActor
struct F9CValueAxisSpanTests {
    @Test("a weight that moves little stands on at least four kilograms")
    func weightSpan() {
        let domain = MetricChartScale.widened(72 ... 74, toSpan: MetricChartScale.minimumSpan(for: .weight, unit: "kg"))
        #expect(domain.upperBound - domain.lowerBound >= 4)
        #expect(domain.lowerBound <= 72 && domain.upperBound >= 74)
    }

    @Test("oxygen never reads past 100 percent")
    func oxygenCap() {
        let domain = MetricChartScale.widened(96 ... 99, toSpan: 10, capsAtHundred: true)
        #expect(domain.upperBound == 100)
        #expect(domain.lowerBound == 90)
    }

    @Test("card and full screen share one value domain rule")
    func sharedDomain() {
        let weight = [SeriesPoint(id: "a", at: .now, value: 72, secondary: nil), SeriesPoint(id: "b", at: .now, value: 74, secondary: nil)]
        let domain = MetricChartScale.valueDomain(points: weight, references: [], kind: .weight, unit: "kg", useLog: false)
        #expect(domain.upperBound - domain.lowerBound >= 4)
        let sleep = [SeriesPoint(id: "c", at: .now, value: 6.8, secondary: nil), SeriesPoint(id: "d", at: .now, value: 7.6, secondary: nil)]
        #expect(MetricChartScale.valueDomain(points: sleep, references: [], kind: .sleep, unit: "h", useLog: false)
            == MetricDurationFormat.hourDomain(values: [6.8, 7.6]))
    }

    @Test("a wide series keeps its own axis")
    func wideSeries() {
        #expect(MetricChartScale.widened(60 ... 120, toSpan: 20) == 60 ... 120)
        #expect(MetricChartScale.minimumSpan(for: .weight, unit: "lb") == nil)
        #expect(MetricChartScale.minimumSpan(for: .steps, unit: "") == nil)
    }
}
