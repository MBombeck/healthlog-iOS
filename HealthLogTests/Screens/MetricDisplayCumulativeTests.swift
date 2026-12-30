import Foundation
@testable import HealthLog
import Testing

/// **V0.5.4-BF-3 regression guard.** Cumulative kinds (Steps; future
/// active-energy / flights / distance / time-in-daylight tiles when their
/// `MetricKind` cases land) must display today's day-cumulative sum on
/// the tile value, not the latest single sample. Operator-reported v0.5.3
/// bug: "Schritte zeigt nicht den Tagesgesamtwert" — `latest.primaryValue`
/// on a HK setup that emits per-sample step rows landed as the most
/// recent batch's count, not the full day's cumulative.
@Suite("MetricDisplay — V0.5.4-BF-3 cumulative day-sum")
struct MetricDisplayCumulativeTests {
    /// Anchor "today" at noon so we have headroom for samples earlier in
    /// the day without crossing a calendar boundary at test time.
    private static let now: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 5
        components.day = 17
        components.hour = 12
        components.minute = 0
        return Calendar.current.date(from: components) ?? .now
    }()

    private static func stepSample(at: Date, value: Double) -> HealthLog.Measurement {
        HealthLog.Measurement(
            id: UUID().uuidString,
            kind: .steps,
            recordedAt: at,
            value: .scalar(value),
            source: .appleHealth
        )
    }

    private static func metric() -> DashboardMetric {
        DashboardMetric(
            id: "steps",
            kind: .steps,
            title: "Schritte",
            latestValue: nil,
            secondaryValue: nil,
            unit: "Schritte",
            trend: .up,
            sparkline: [],
            updatedAt: nil
        )
    }

    @Test("isCumulative is true for .steps")
    func stepsIsCumulative() {
        #expect(MetricKind.steps.isCumulative == true)
    }

    @Test("isCumulative is false for non-cumulative kinds (weight, BP, pulse, sleep)")
    func nonCumulativeKindsReturnFalse() {
        #expect(MetricKind.weight.isCumulative == false)
        #expect(MetricKind.bloodPressure.isCumulative == false)
        #expect(MetricKind.pulse.isCumulative == false)
        #expect(MetricKind.sleep.isCumulative == false)
        #expect(MetricKind.bodyFat.isCumulative == false)
    }

    @Test("cumulativeTodaySum sums every same-day sample")
    func sumsSameDaySamples() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        let samples = [
            Self.stepSample(at: dayStart.addingTimeInterval(3 * 3600), value: 2400),
            Self.stepSample(at: dayStart.addingTimeInterval(7 * 3600), value: 3200),
            Self.stepSample(at: dayStart.addingTimeInterval(11 * 3600), value: 2600)
        ]
        let sum = MetricDisplay.cumulativeTodaySum(samples: samples, now: Self.now, calendar: calendar)
        #expect(sum == 8200)
    }

    @Test("two sources writing today's total are not added up (bughunt #4)")
    func sourcesAreNotAddedUp() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        func row(_ source: MeasurementSource, _ value: Double, hour: Double) -> HealthLog.Measurement {
            HealthLog.Measurement(
                id: UUID().uuidString,
                kind: .activeEnergy,
                recordedAt: dayStart.addingTimeInterval(hour * 3600),
                value: .scalar(value),
                source: source
            )
        }
        // Apple Health and Oura each write the day's active energy.
        let doubled = [row(.appleHealth, 300, hour: 1), row(.appleHealth, 220, hour: 9), row(.oura, 505, hour: 10)]
        #expect(MetricDisplay.cumulativeTodaySum(samples: doubled, now: Self.now, calendar: calendar) == 520)
        // A tie picks the same source every time.
        let tie = [row(.garmin, 400, hour: 2), row(.appleHealth, 400, hour: 3)]
        let first = MetricDisplay.cumulativeTodaySum(samples: tie, now: Self.now, calendar: calendar)
        #expect(first == 400)
    }

    @Test("cumulativeTodaySum ignores yesterday's samples")
    func ignoresYesterdaySamples() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        let yesterdayNoon = dayStart.addingTimeInterval(-12 * 3600)
        let todayMorning = dayStart.addingTimeInterval(3 * 3600)
        let samples = [
            Self.stepSample(at: yesterdayNoon, value: 12345),
            Self.stepSample(at: todayMorning, value: 4321)
        ]
        let sum = MetricDisplay.cumulativeTodaySum(samples: samples, now: Self.now, calendar: calendar)
        #expect(sum == 4321)
    }

    @Test("cumulativeTodaySum returns nil when no same-day sample exists")
    func returnsNilWhenNoTodaySample() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        let twoDaysAgo = dayStart.addingTimeInterval(-2 * 86400)
        let samples = [Self.stepSample(at: twoDaysAgo, value: 5000)]
        let sum = MetricDisplay.cumulativeTodaySum(samples: samples, now: Self.now, calendar: calendar)
        #expect(sum == nil)
    }

    @Test("MetricDisplay shows today's day-cumulative for .steps tile")
    func tileValueIsTodayCumulative() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        let samples = [
            Self.stepSample(at: dayStart.addingTimeInterval(2 * 3600), value: 2100),
            Self.stepSample(at: dayStart.addingTimeInterval(8 * 3600), value: 3900)
        ]
        // "latest" by recordedAt is the second sample (3_900). Pre-BF-3
        // the tile rendered 3_900. Post-BF-3 it must render the day total
        // 6_000.
        guard let latest = samples.max(by: { $0.recordedAt < $1.recordedAt }) else {
            Issue.record("test fixture has no samples")
            return
        }
        let dataState: MetricDataState = .ready(latest: latest, samples: samples)
        let display = MetricDisplay(metric: Self.metric(), dataState: dataState, now: Self.now, calendar: calendar)
        // Schritte uses `.groupedInteger` formatting via the descriptor.
        // Strip every locale-grouping separator (NB-space, narrow NB-space,
        // dot, comma, regular space) so the test is locale-agnostic — the
        // bug we are guarding against is "tile renders 3900 instead of
        // 6000" and that's a digit-sequence check, not a glyph check.
        let digits = display.valueText
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
        #expect(digits == "6000", "Expected digit-sequence 6000, got \(display.valueText) (digits: \(digits))")
    }

    @Test("MetricDisplay falls back to latest.primaryValue when no today sample")
    func fallsBackToLatestWhenNoToday() {
        let calendar = Calendar.current
        let twoDaysAgo = calendar.startOfDay(for: Self.now).addingTimeInterval(-2 * 86400 + 3600)
        let onlyOldSample = Self.stepSample(at: twoDaysAgo, value: 7777)
        let dataState: MetricDataState = .ready(latest: onlyOldSample, samples: [onlyOldSample])
        let display = MetricDisplay(metric: Self.metric(), dataState: dataState, now: Self.now, calendar: calendar)
        #expect(
            display.valueText.contains("7777")
                || display.valueText.contains("7,777")
                || display.valueText.contains("7.777")
        )
        // The figure stands with its day, not as today's.
        #expect(display.totalDay == HLDateFormat.dayMonth(twoDaysAgo))
        #expect(display.secondaryLine == display.totalDay)
    }

    // MARK: - A total without today's rows names its day

    /// 06:30, before the first upload of the day.
    private static let morning = Calendar.current.startOfDay(for: now).addingTimeInterval(6.5 * 3600)

    private static func row(
        _ kind: MetricKind,
        _ value: Double,
        at date: Date,
        source: MeasurementSource = .appleHealth
    ) -> HealthLog.Measurement {
        HealthLog.Measurement(id: UUID().uuidString, kind: kind, recordedAt: date, value: .scalar(value), source: source)
    }

    private static func card(_ kind: MetricKind, latest: Double? = nil, updatedAt: Date? = nil) -> DashboardMetric {
        DashboardMetric(
            id: kind.rawValue, kind: kind, title: "", latestValue: latest, secondaryValue: nil,
            unit: "", trend: .flat, sparkline: [], updatedAt: updatedAt
        )
    }

    private static func state(_ rows: [HealthLog.Measurement]) throws -> MetricDataState {
        try .ready(latest: #require(rows.max { $0.recordedAt < $1.recordedAt }), samples: rows)
    }

    @Test("Yesterday's total says so in the morning, for every sum-per-day kind", arguments: MetricKind.allCases.filter(\.isCumulative))
    func yesterdayIsNamed(kind: MetricKind) throws {
        let yesterday = Self.morning.addingTimeInterval(-9 * 3600) // 21:30, nine hours ago
        let state = try Self.state([Self.row(kind, 11240, at: yesterday)])
        let display = MetricDisplay(metric: Self.card(kind), dataState: state, now: Self.morning)
        #expect(display.valueText != "—")
        #expect(display.totalDay == String(localized: "Yesterday"))
        #expect(display.secondaryLine == String(localized: "Yesterday"))
        #expect(!display.isEmptyForDisplay)

        // Before the state resolves, the summary card's own date says it.
        let snapshot = MetricDisplay(
            metric: Self.card(kind, latest: 11240, updatedAt: yesterday), dataState: .loading, now: Self.morning
        )
        #expect(snapshot.valueText == display.valueText)
        #expect(snapshot.totalDay == String(localized: "Yesterday"))
    }

    @Test("Today's rows and a live read carry no day")
    func todayIsPlain() throws {
        let yesterday = Self.morning.addingTimeInterval(-9 * 3600)
        let both = try Self.state([Self.row(.steps, 11240, at: yesterday), Self.row(.steps, 80, at: Self.morning)])
        let today = MetricDisplay(metric: Self.card(.steps), dataState: both, now: Self.morning)
        #expect(today.valueText == "80")
        #expect(today.totalDay == nil && today.secondaryLine == nil)

        let old = try Self.state([Self.row(.steps, 11240, at: yesterday)])
        let live = MetricDisplay(metric: Self.card(.steps), dataState: old, now: Self.morning, liveTodayStepsOverride: 42)
        #expect(live.valueText == "42")
        #expect(live.totalDay == nil && live.secondaryLine == nil)
    }

    @Test("An earlier day is one source's total too, not the last row and not two sources added")
    func earlierDayIsOneSourcesTotal() throws {
        let evening = Self.morning.addingTimeInterval(-9 * 3600)
        let rows = [
            Self.row(.activeEnergy, 300, at: evening.addingTimeInterval(-6 * 3600)),
            Self.row(.activeEnergy, 220, at: evening.addingTimeInterval(-3600)),
            Self.row(.activeEnergy, 505, at: evening, source: .oura)
        ]
        let display = try MetricDisplay(metric: Self.card(.activeEnergy), dataState: Self.state(rows), now: Self.morning)
        #expect(display.valueText == MetricDisplay(
            metric: Self.card(.activeEnergy, latest: 520), dataState: .loading, now: Self.morning
        ).valueText)
    }

    @Test("The 25 hour day of the clock change is still one day back")
    func clockChange() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 0, minute: 30)))
        let sunday = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 0, minute: 10)))
        #expect(MetricDisplay.dayName(sunday, now: monday, calendar: calendar) == String(localized: "Yesterday"))
        #expect(MetricDisplay.dayName(monday, now: monday, calendar: calendar) == nil)
        #expect(MetricDisplay.dayName(sunday.addingTimeInterval(-3600), now: monday, calendar: calendar) != String(localized: "Yesterday"))
    }

    @Test("The tile prints and speaks the same figure and day")
    @MainActor
    func tileFollows() throws {
        let yesterday = Calendar.current.startOfDay(for: .now).addingTimeInterval(-3 * 3600)
        let tile = try HLDashboardTile(
            metric: Self.card(.activeEnergy), size: .row, dataState: Self.state([Self.row(.activeEnergy, 480, at: yesterday)])
        )
        #expect(tile.formattedValueText == tile.display.valueText)
        #expect(tile.display.totalDay == String(localized: "Yesterday"))
        #expect(tile.spokenLabel(tile.display).contains(String(localized: "Yesterday")))
    }

    @Test("Non-cumulative kind .weight still uses latest.primaryValue (no day-sum)")
    func weightTileUnchanged() {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: Self.now)
        let s1 = HealthLog.Measurement(
            id: "1",
            kind: .weight,
            recordedAt: dayStart.addingTimeInterval(3 * 3600),
            value: .scalar(72.0),
            source: .manual
        )
        let s2 = HealthLog.Measurement(
            id: "2",
            kind: .weight,
            recordedAt: dayStart.addingTimeInterval(9 * 3600),
            value: .scalar(72.4),
            source: .manual
        )
        let dataState: MetricDataState = .ready(latest: s2, samples: [s1, s2])
        let metric = DashboardMetric(
            id: "weight",
            kind: .weight,
            title: "Gewicht",
            latestValue: nil,
            secondaryValue: nil,
            unit: "kg",
            trend: .flat,
            sparkline: [],
            updatedAt: nil
        )
        let display = MetricDisplay(metric: metric, dataState: dataState, now: Self.now, calendar: calendar)
        // Latest weight is 72.4 — the day-sum (144.4) would be nonsensical
        // for a non-cumulative metric. Pin that we don't accidentally
        // route weight through the sum path.
        #expect(display.valueText.contains("72") && !display.valueText.contains("144"))
    }
}
