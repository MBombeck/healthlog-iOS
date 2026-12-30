import Foundation
@testable import HealthLog
import Testing

/// Three fields server 1.51.0 adds to answers the app reads already (dev
/// #283): the medication of the GLP-1 comparison, the rhythm of closed plans
/// and the binding day totals of the steps. Each is recognised by being there.
@Suite("Read fields, contract 1.51")
struct ReadFieldsContractTests {
    // MARK: - GLP-1 comparison

    @Test("the comparison stands on the page of the medication with this id, whatever it is called")
    func plateau() throws {
        func medication(_ id: String, _ name: String) -> Medication {
            Medication(id: id, name: name, dose: "7.5 mg", treatmentClass: "GLP1", schedule: MedicationSchedule(times: []), active: true)
        }
        let answer: Glp1Plateau.Answer = try Contract151.answer("glp1-plateau")
        let plateau = try #require(answer.plateau)
        let mine = medication("cm0example0000000000000001", "Wochenspritze")
        let namesake = medication("other", "Trulicity")
        #expect(plateau.belongs(to: mine, among: [mine, namesake]))
        #expect(!plateau.belongs(to: namesake, among: [mine, namesake]))
    }

    @Test("the server's own answers read, with and without a comparison")
    func plateauExamples() throws {
        let found: Glp1Plateau.Answer = try Contract151.answer("small/insights-glp1-plateau.get")
        #expect(found.plateau?.medicationId?.isEmpty == false)
        let none: Glp1Plateau.Answer = try Contract151.answer("small/insights-glp1-plateau.get-none")
        #expect(none.plateau == nil)
    }

    // MARK: - Rhythm of closed plans

    private static func history() throws -> MedicationPlanHistory {
        try Contract151.answer("schedule-revisions")
    }

    @Test("a closed plan says how often it held, row by row")
    func rhythms() throws {
        let revisions = try Self.history().revisions
        let weekly = MedicationPlanHistoryText.plan(revisions[0], oneShot: false)
        #expect(weekly.hasPrefix(MedicationRhythmText.words(rule: "FREQ=WEEKLY;BYDAY=WE")))
        #expect(weekly.contains(ClockTimeText.wire("08:00")))
        let two = MedicationPlanHistoryText.plan(revisions[1], oneShot: false).split(separator: "\n")
        #expect(two.count == 2)
        #expect(two.first?.hasPrefix(String(localized: "Daily")) == true)
        #expect(two.last?.contains(String(localized: "med.plan.rhythm.rolling \(3)")) == true)
        let cyclic = MedicationPlanHistoryText.plan(revisions[2], oneShot: false)
        #expect(cyclic.contains(String(localized: "med.plan.rhythm.weeksOff \(1)")))
        #expect(MedicationPlanHistoryText.plan(revisions[3], oneShot: false) == String(localized: "meds.quick.asneeded.header"))
        #expect(MedicationPlanHistoryText.plan(revisions[5], oneShot: false) == String(localized: "med.plan.history.noTimes"))
    }

    @Test("the server's own plans: only the readable one without any rule is daily, the unreadable one says so")
    func serverRhythms() throws {
        let history: MedicationPlanHistory = try Contract151.answer("small/medications-id-schedule-revisions.get")
        let texts = history.revisions.map { MedicationPlanHistoryText.plan($0, oneShot: false) }
        let daily = String(localized: "Daily")
        #expect(texts[0].hasPrefix(daily))
        #expect(texts[1].hasPrefix(String(localized: "med.plan.rhythm.unreadable")))
        #expect(texts[2].hasPrefix(String(localized: "med.plan.rhythm.custom")))
        #expect(texts[5].contains(String(localized: "med.plan.rhythm.rolling \(7)")))
        #expect(texts[6].hasPrefix(MedicationRhythmText.words(rule: "FREQ=WEEKLY;BYDAY=WE")))
        #expect(texts[1 ... 2].allSatisfy { !$0.contains(daily) })
    }

    /// Dose safety: a rhythm nobody can read arrives with every field `null`,
    /// like a daily plan. An old weekly injection must not read "Daily".
    @Test("a plan without any rhythm field names its times and never claims to be daily")
    func unreadableIsNotDaily() throws {
        let silent = try #require(Self.history().revisions[4].entries.first?.rhythm)
        #expect(MedicationRhythmText.closed(silent) == nil)
        let text = try MedicationPlanHistoryText.plan(Self.history().revisions[4], oneShot: false)
        #expect(!text.contains(String(localized: "Daily")))
        // The server tells the two cases apart.
        let custom = String(localized: "med.plan.rhythm.custom")
        #expect(MedicationRhythmText
            .closed(.init(scheduleType: "SCHEDULED", rhythmUnreadable: true)) == String(localized: "med.plan.rhythm.unreadable"))
        #expect(MedicationRhythmText.closed(.init(scheduleType: "SCHEDULED", rhythmUnreadable: false)) == String(localized: "Daily"))
        #expect(MedicationRhythmText.closed(.init(scheduleType: "CYCLIC")) == custom)
        #expect(MedicationRhythmText.closed(.init(scheduleType: "SCHEDULED", rrule: "FREQ=MONTHLY;BYDAY=1MO")) == custom)
    }

    @Test("a server without the fields shows the times as before; a medication taken once has no rhythm")
    func withoutRhythm() throws {
        let old = #"{"timesOfDay":["08:00"],"label":null,"dose":"5 mg","scheduleType":"SCHEDULED"}"#
        let entry = try JSONDecoder.hlDefault.decode(MedicationPlanHistory.Entry.self, from: Data(old.utf8))
        #expect(entry.rhythm == nil)
        let weekly = try Self.history().revisions[0]
        #expect(MedicationPlanHistoryText.plan(weekly, oneShot: true) == MedicationPlanHistoryText.times(weekly))
        let again = try JSONDecoder.hlDefault.decode(MedicationPlanHistory.self, from: JSONEncoder.hlDefault.encode(Self.history()))
        #expect(try again == Self.history())
    }

    // MARK: - Steps per day

    private static func steps() throws -> MeasurementSeries {
        try Contract151.answer("series-steps-day-totals")
    }

    @Test("the days are the server's: one point each, on its own day in every zone")
    func dayTotals() throws {
        let series = try Self.steps()
        #expect(series.points.map(\.value) == [8212, 1840])
        #expect(series.points.map(\.id) == ["day:2026-12-23", "day:2026-12-24"])
        #expect(series.points.map { CalendarDate.key(forPicked: $0.at) } == ["2026-12-23", "2026-12-24"])
        #expect(series.points.allSatisfy { Measurement.isSyntheticServerRowID($0.id) })
        #expect(series.stats.count == 2)
        #expect(series.stats.max == 8212)
        #expect(series.stats.mean == 5026)
    }

    @Test("the server's own days: each one counted from its own source, never added up from the readings")
    func serverDays() throws {
        let series: MeasurementSeries = try Contract151.answer("small/measurements-series.get-steps")
        #expect(series.points.map(\.value) == [7440, 8000, 8212, 1840])
        let rows = MeasurementsRepository.measurements(fromCumulative: series, kind: .steps)
        #expect(rows.map(\.source) == [.appleHealth, .garmin, .appleHealth, .appleHealth])
        #expect(series.change != nil, "without today, as the server formed it")
    }

    /// Somebody who travelled east is a day ahead of the profile.
    @Test("a last day that is the profile's tomorrow stays, as the newest point on its own day")
    func tomorrow() throws {
        let calendar = Calendar.current
        let keys = try (0 ... 1).map { try CalendarDate.key(forPicked: #require(calendar.date(byAdding: .day, value: $0, to: .now))) }
        let days = keys.map { #"{"day":"\#($0)","value":4000,"source":"APPLE_HEALTH"}"# }.joined(separator: ",")
        let series = try Self.series(#","dayTotals":[\#(days)]"#)
        #expect(series.points.count == 2)
        #expect(series.points.map { CalendarDate.key(forPicked: $0.at) } == keys)
        #expect(series.onDeviceDays().points.compactMap(\.dayKey) == keys)
        let domain = try #require(MetricChartScale.xDomain(for: .month, dates: series.points.map(\.at), now: .now))
        #expect(domain.contains(series.points[1].at))
    }

    @Test("the totals survive the cache and a thinned series")
    func dayTotalsStay() throws {
        let series = try Self.steps()
        let cached = try JSONDecoder.hlDefault.decode(MeasurementSeries.self, from: JSONEncoder.hlDefault.encode(series))
        #expect(cached.dayTotals == series.dayTotals)
        #expect(cached.points.map(\.value) == series.points.map(\.value))
        #expect(series.replacing(points: []).dayTotals == series.dayTotals)
    }

    private static func series(_ rows: String, kind: String = "steps") throws -> MeasurementSeries {
        let json = #"""
        {"kind":"\#(kind)","unit":"steps","points":[{"id":"a","at":"2026-12-24T07:00:00.000Z","value":7,"secondary":null}],
         "stats":{"mean":7,"min":7,"max":7,"stdDev":0,"count":1}\#(rows)}
        """#
        return try JSONDecoder.hlDefault.decode(MeasurementSeries.self, from: Data(json.utf8))
    }

    @Test("without the field, and for another kind, the readings stay as they came")
    func withoutTotals() throws {
        #expect(try Self.series("").points.map(\.id) == ["a"])
        #expect(try Self.series("").dayTotals == nil)
        #expect(try Self.series(#","dayTotals":[]"#).points.isEmpty)
        #expect(try Self.series(#","dayTotals":[{"day":"2026-12-24","value":9,"source":"X"}]"#, kind: "weight").points.map(\.id) == ["a"])
    }

    @Test("each day names its own source, and the phone's count stands in for today only where it is the phone's")
    func sources() throws {
        let today = CalendarDate.key(forPicked: .now)
        func steps(_ source: String) throws -> MeasurementSeries {
            try Self.series(#","dayTotals":[{"day":"\#(today)","value":4000,"source":"\#(source)"}]"#)
        }
        let garmin = try steps("GARMIN")
        let rows = MeasurementsRepository.measurements(fromCumulative: garmin, kind: .steps)
        #expect(rows.map(\.source) == [.garmin])
        #expect(!garmin.phoneCountsToday())
        #expect(MetricDisplay.liveTodaySteps(3000, samples: rows) == nil)
        let apple = try steps("APPLE_HEALTH")
        #expect(apple.phoneCountsToday())
        #expect(MetricDisplay
            .liveTodaySteps(3000, samples: MeasurementsRepository.measurements(fromCumulative: apple, kind: .steps)) == 3000)
        #expect(try MeasurementsRepository.measurements(fromCumulative: steps("NEW_WATCH"), kind: .steps).map(\.source) == [.unknown])
        #expect(try Self.series("").phoneCountsToday())
    }
}
