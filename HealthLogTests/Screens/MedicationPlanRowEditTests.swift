import Foundation
@testable import HealthLog
import Testing

/// #283: editing one schedule of a plan with several rhythms. The write
/// replaces every row, so the ones left alone have to go back exactly as they
/// came, and no edit may double a dose or lose one.
@Suite("One schedule of several is edited, the others go back as they came")
struct MedicationPlanRowEditTests {
    /// Weekdays, the weekend, twice a month: the last one is a rule the app's
    /// own model reads as "the 1st" only.
    private static let json = #"""
    {"id":"m","name":"Test","dose":"50 µg","treatmentClass":"GENERIC","active":true,"notificationsEnabled":true,
    "oneShot":false,"asNeeded":false,"trackIntake":true,"schedules":[
    {"id":"a","windowStart":"07:00","windowEnd":"09:00","label":"Werktags","dose":"1 Tablette","unitsPerDose":1,
     "resolvedUnitsPerDose":1,"daysOfWeek":null,"timesOfDay":["08:00"],"reminderGraceMinutes":45,
     "rrule":"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR","rollingIntervalDays":null,"scheduleType":"SCHEDULED",
     "cyclicOnWeeks":null,"cyclicOffWeeks":null,"doseWindows":[{"timeOfDay":"08:00","start":"07:00","end":"09:00"}]},
    {"id":"b","windowStart":"10:00","windowEnd":"10:00","label":"Wochenende","dose":"0.5 Tablette","unitsPerDose":0.5,
     "resolvedUnitsPerDose":0.5,"daysOfWeek":"i2;0,6","timesOfDay":["10:00"],"reminderGraceMinutes":null,"rrule":null,
     "rollingIntervalDays":null,"scheduleType":"SCHEDULED","cyclicOnWeeks":null,"cyclicOffWeeks":null},
    {"id":"c","windowStart":"20:00","windowEnd":"20:00","label":null,"dose":null,"unitsPerDose":null,
     "resolvedUnitsPerDose":1,"daysOfWeek":null,"timesOfDay":["20:00"],"reminderGraceMinutes":null,
     "rrule":"FREQ=MONTHLY;BYMONTHDAY=1,15","rollingIntervalDays":null,"scheduleType":"SCHEDULED",
     "cyclicOnWeeks":null,"cyclicOffWeeks":null}]}
    """#

    private static func plan(_ json: String = json) throws -> MedicationPlanRows {
        try MedicationPlanRows(JSONDecoder.hlDefault.decode(MedicationWireDTO.self, from: Data(json.utf8)))
    }

    private static func body(_ plan: MedicationPlanRows) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(MedicationPlanReplaceBody(plan))) as? [String: Any])
    }

    private static func time(_ hour: Int, _ minute: Int = 0) -> TimeOfDay {
        TimeOfDay(hour: hour, minute: minute)
    }

    private static func opened(_ plan: MedicationPlanRows, _ index: Int) throws -> MedicationPlanRowEdit {
        try #require(MedicationPlanRowEdit(plan.rows[index]))
    }

    @Test("a moved time changes that time only; name, dose, units, grace and the rule stay")
    func movedTime() throws {
        let plan = try Self.plan()
        var edit = try Self.opened(plan, 0)
        edit.times = [Self.time(8, 30)]
        let next = try plan.applying(.edit(index: 0, edit))
        #expect(Array(next.rows.dropFirst()) == Array(plan.rows.dropFirst()), "the other rows are untouched")
        let row = next.rows[0]
        #expect(row.timesOfDay == ["08:30"])
        #expect(row.rrule == plan.rows[0].rrule)
        #expect(row.label == "Werktags" && row.dose == "1 Tablette" && row.unitsPerDose == 1)
        #expect(row.reminderGraceMinutes == 45)
        #expect(row.windowStart == "07:00" && row.windowEnd == "09:00", "the server pulls the window where it must")
        #expect(row.doseWindows == nil, "a window names its dose time; the old one is gone")
    }

    @Test("a rule the app reads only in part goes back whole while just the time moves")
    func partlyReadRule() throws {
        let plan = try Self.plan()
        var edit = try Self.opened(plan, 2)
        #expect(edit.kind == .monthly && edit.sub.dayOfMonth == 1)
        edit.times = [Self.time(21)]
        #expect(try plan.applying(.edit(index: 2, edit)).rows[2].rrule == "FREQ=MONTHLY;BYMONTHDAY=1,15")
    }

    @Test("a rule the app reads only in part takes no new rhythm: the 15th or the end would be gone", arguments: [
        "FREQ=MONTHLY;BYMONTHDAY=1,15", "FREQ=MONTHLY;BYMONTHDAY=1;UNTIL=20270630T215959Z", "FREQ=MONTHLY;BYMONTHDAY=-1",
        "FREQ=DAILY;INTERVAL=3", "FREQ=DAILY;COUNT=10", "FREQ=DAILY;BYDAY=MO,WE", "FREQ=WEEKLY",
        "FREQ=YEARLY;INTERVAL=2;BYMONTH=3;BYMONTHDAY=1",
        "FREQ=MONTHLY;INTERVAL=18;BYMONTHDAY=1", "FREQ=WEEKLY;INTERVAL=2"
    ])
    func unreadRuleKeepsItsRhythm(rule: String) throws {
        var plan = try Self.plan()
        plan.rows[2] = MedicationScheduleDTO(
            windowStart: "20:00", windowEnd: "20:00", timesOfDay: ["20:00"], rrule: rule, scheduleType: .scheduled
        )
        let opened = try Self.opened(plan, 2)
        var day = opened, kind = opened, time = opened
        day.sub.dayOfMonth = 5
        day.sub.weekdays = [.fri]
        day.sub.intervalWeeks = 7
        day.sub.intervalMonths = 5
        day.sub.yearlyDate = Date(timeIntervalSince1970: 0)
        if day.changes(opened) {
            #expect(throws: MedicationPlanRows.Refusal.incomplete) { try plan.applying(.edit(index: 2, day)) }
        }
        kind.kind = .rolling
        #expect(throws: MedicationPlanRows.Refusal.incomplete) { try plan.applying(.edit(index: 2, kind)) }
        time.times = [Self.time(21)]
        let row = try plan.applying(.edit(index: 2, time)).rows[2]
        #expect(row.rrule == rule && row.timesOfDay == ["21:00"])
        #expect(MedicationPlanRowEdit.fixedRhythm(of: plan.rows[2]) != nil, "the page says the rhythm instead of offering the picker")
    }

    @Test("a rule the picker holds whole stays changeable, however it is spelled", arguments: [
        "FREQ=DAILY", "FREQ=DAILY;INTERVAL=1", "FREQ=WEEKLY;BYDAY=FR,MO", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO", "FREQ=MONTHLY;BYMONTHDAY=01",
        "FREQ=MONTHLY;INTERVAL=3;BYMONTHDAY=1", "FREQ=YEARLY;BYMONTHDAY=1;BYMONTH=3"
    ])
    func wholeRuleIsChangeable(rule: String) throws {
        var plan = try Self.plan()
        plan.rows[2] = MedicationScheduleDTO(windowStart: "20:00", timesOfDay: ["20:00"], rrule: rule, scheduleType: .scheduled)
        #expect(MedicationPlanRowEdit.fixedRhythm(of: plan.rows[2]) == nil)
        var edit = try Self.opened(plan, 2)
        edit.kind = .rolling
        #expect(try plan.applying(.edit(index: 2, edit)).rows[2].rrule == nil)
    }

    @Test("another rhythm replaces the old one and leaves nothing of it")
    func otherRhythm() throws {
        let plan = try Self.plan()
        var edit = try Self.opened(plan, 1)
        #expect(edit.kind == .everyNWeeks && edit.sub.intervalWeeks == 2)
        edit.kind = .rolling
        edit.sub.rollingDays = 10
        let row = try plan.applying(.edit(index: 1, edit)).rows[1]
        #expect(row.rollingIntervalDays == 10)
        #expect(row.rrule == nil && row.daysOfWeek == nil && row.cyclicOnWeeks == nil)
        #expect(row.timesOfDay == ["10:00"] && row.dose == "0.5 Tablette" && row.unitsPerDose == 0.5)
    }

    @Test("a cycle takes new counts, but not where days inside it would go unsaid")
    func cycleCounts() throws {
        var plan = try Self.plan()
        plan.rows = [
            MedicationScheduleDTO(
                windowStart: "08:00", windowEnd: "08:00", timesOfDay: ["08:00"], rrule: "FREQ=DAILY",
                cyclicOnWeeks: 3, cyclicOffWeeks: 1, scheduleType: .cyclic
            ),
            plan.rows[2]
        ]
        var edit = try Self.opened(plan, 0)
        edit.sub.cyclicOffWeeks = 2
        let row = try plan.applying(.edit(index: 0, edit)).rows[0]
        #expect(row.rrule == "FREQ=DAILY" && row.scheduleType == .cyclic)
        #expect(row.cyclicOnWeeks == 3 && row.cyclicOffWeeks == 2)

        plan.rows[0] = MedicationScheduleDTO(
            windowStart: "08:00", windowEnd: "08:00", timesOfDay: ["08:00"], rrule: "FREQ=WEEKLY;BYDAY=MO",
            cyclicOnWeeks: 3, cyclicOffWeeks: 1, scheduleType: .cyclic
        )
        #expect(throws: MedicationPlanRows.Refusal.incomplete) { try plan.applying(.edit(index: 0, edit)) }
        let words = try #require(MedicationPlanRowEdit.fixedRhythm(of: plan.rows[0]))
        #expect(words.contains(MedicationPlanText.weekdayLabel([.mon])), "the Monday is said")
        var german = Calendar(identifier: .gregorian)
        german.locale = Locale(identifier: "de_DE")
        german.firstWeekday = 2
        #expect(MedicationPlanText.weekdayLabel([.sun, .sat], calendar: german) == "Sa, So")
    }

    @Test("the body: weekdays as numbers, no read-only field, every row there")
    func wireBody() throws {
        let body = try Self.body(Self.plan())
        #expect(Set(body.keys) == ["schedules"], "a tracked medication names nothing else")
        let rows = try #require(body["schedules"] as? [[String: Any]])
        #expect(rows.count == 3)
        #expect(rows[1]["daysOfWeek"] as? [Int] == [0, 6])
        #expect(rows[1]["intervalWeeks"] as? Int == 2)
        #expect(rows[0]["daysOfWeek"] == nil && rows[0]["intervalWeeks"] == nil)
        #expect(rows[2]["rrule"] as? String == "FREQ=MONTHLY;BYMONTHDAY=1,15")
        #expect(rows.allSatisfy { $0["resolvedUnitsPerDose"] == nil && $0["id"] == nil && $0["windowEnd"] != nil })
    }

    @Test("a record keeps its rows elsewhere and says so in the write")
    func record() throws {
        let json = Self.json
            .replacingOccurrences(
                of: #""trackIntake":true,"schedules":"#,
                with: #""trackIntake":false,"schedules":[],"recordedSchedules":"#
            )
        let plan = try Self.plan(json)
        #expect(plan.isRecord && plan.rows.count == 3)
        #expect(try Self.body(plan)["trackIntake"] as? Bool == false)
    }

    @Test("two rows never dose in the same minute of the same day")
    func clashes() throws {
        let plan = try Self.plan()
        // The weekend may dose at the weekdays' time …
        var weekend = try Self.opened(plan, 1)
        weekend.times = [Self.time(8)]
        #expect(throws: Never.self) { try plan.applying(.edit(index: 1, weekend)) }
        // … a daily row may not, and the 1st can be any day of the week.
        weekend.kind = .daily
        #expect(throws: MedicationPlanRows.Refusal.clash) { try plan.applying(.edit(index: 1, weekend)) }
        weekend.times = [Self.time(20)]
        #expect(throws: MedicationPlanRows.Refusal.clash) { try plan.applying(.edit(index: 1, weekend)) }
        #expect(throws: MedicationPlanRows.Refusal.clash) {
            try plan.applying(.add(MedicationPlanRowEdit(kind: .daily, sub: .makeDefault(), times: [Self.time(10)])))
        }
    }

    @Test("nothing to write is no write: untouched, no time, a time twice, two times on a flexible interval")
    func incomplete() throws {
        let plan = try Self.plan()
        let edit = try Self.opened(plan, 0)
        var none = edit, twice = edit, flexible = edit
        none.times = []
        twice.times = [Self.time(9), Self.time(9)]
        flexible.kind = .rolling
        flexible.times = [Self.time(9), Self.time(12)]
        for refused in [edit, none, twice, flexible] {
            #expect(throws: MedicationPlanRows.Refusal.incomplete) { try plan.applying(.edit(index: 0, refused)) }
        }
        #expect(throws: MedicationPlanRows.Refusal.incomplete) { try plan.applying(.edit(index: 7, edit)) }
    }

    @Test("adding appends one, removing takes one, the last planned one stays")
    func addAndRemove() throws {
        let plan = try Self.plan()
        let added = try plan.applying(.add(.new()))
        #expect(Array(added.rows.prefix(3)) == plan.rows)
        #expect(added.rows[3].timesOfDay == ["12:00"] && added.rows[3].rrule == "FREQ=DAILY" && added.rows[3].scheduleType == .scheduled)
        #expect(try plan.applying(.remove(index: 1)).rows == [plan.rows[0], plan.rows[2]])
        var single = plan
        single.rows = [plan.rows[0], MedicationScheduleDTO(windowStart: "08:00", scheduleType: .prn)]
        #expect(!single.canRemove(0) && single.canRemove(1))
        #expect(throws: MedicationPlanRows.Refusal.lastRow) { try single.applying(.remove(index: 0)) }
    }

    @Test("a row of a type this build cannot name keeps the whole plan read-only")
    func unknownType() throws {
        var plan = try Self.plan()
        #expect(plan.canBeReplaced)
        plan.rows[1] = MedicationScheduleDTO(windowStart: "08:00", scheduleType: .unknown)
        #expect(!plan.canBeReplaced)
    }

    // MARK: - Reading

    @Test("every rhythm reads as itself, and mixed rows each keep their line")
    func words() throws {
        let entries = try Self.plan().rows.map { ScheduleEntry.fromDTO($0, oneShot: false) }
        let daily = MedicationPlanText.line(MedicationSchedule(times: [Self.time(20)]))
        #expect(MedicationRhythmText.line(entries[2]) != daily, "a monthly dose is not a daily one")
        let plan = try #require(MedicationPlanText.line(MedicationSchedule(entries: entries)))
        #expect(plan.split(separator: "\n").count == 3)
        let monthly = try #require(MedicationPlanText.line(MedicationSchedule(entries: [entries[2]])))
        #expect(monthly.contains(MedicationRhythmText.words(rule: "FREQ=MONTHLY;BYMONTHDAY=1,15")))
        #expect(try !monthly.hasPrefix(#require(MedicationRhythmText.own(.monthly(day: 1))) + ","), "the 15th is not left out")
    }

    @Test("a stored rule reads whole or says that it is its own, never just the known part")
    func ruleWords() {
        let custom = MedicationRhythmText.words(rule: "FREQ=MONTHLY;BYMONTHDAY=-1")
        #expect(custom == MedicationRhythmText.words(rule: "FREQ=DAILY;COUNT=10"))
        let days = MedicationRhythmText.words(rule: "FREQ=MONTHLY;BYMONTHDAY=15,1")
        #expect(days.contains("15") && days != custom)
        let third = MedicationRhythmText.words(rule: "FREQ=DAILY;INTERVAL=3")
        #expect(third.contains("3") && third != custom)
        let ending = MedicationRhythmText.words(rule: "FREQ=DAILY;UNTIL=20270630T120000Z")
        #expect(ending.contains("2027") && ending != MedicationRhythmText.words(rule: "FREQ=DAILY"))
        #expect(MedicationRhythmText.words(rule: "FREQ=DAILY;UNTIL=soon") == custom)
    }

    @Test("closed plans: times with their dose, each once; a stretch without a plan says so")
    func history() throws {
        let json = #"""
        {"currentSince":"2026-12-01T08:00:00.000Z","revisions":[
        {"id":"r2","validFrom":"2026-10-01T08:00:00.000Z","validUntil":"2026-12-01T08:00:00.000Z","source":"ARCHIVED","entries":[
         {"timesOfDay":["20:00"],"label":null,"dose":"2 tablets","scheduleType":"SCHEDULED"},
         {"timesOfDay":["08:00"],"label":null,"dose":null,"scheduleType":"SCHEDULED"},
         {"timesOfDay":["08:00"],"label":"Weekend","dose":null,"scheduleType":"SCHEDULED"}]},
        {"id":"r1","validFrom":"2026-09-01T08:00:00.000Z","validUntil":"2026-10-01T08:00:00.000Z","source":"MANUAL","entries":[]}]}
        """#
        let history = try JSONDecoder.hlDefault.decode(MedicationPlanHistory.self, from: Data(json.utf8))
        #expect(history.revisions.map(\.id) == ["r2", "r1"])
        let times = MedicationPlanHistoryText.times(history.revisions[0])
        #expect(times == "\(ClockTimeText.wire("08:00")), \(ClockTimeText.wire("20:00")) \(MedicationDoseText.shown("2 tablets"))")
        #expect(!MedicationPlanHistoryText.times(history.revisions[1]).isEmpty)
        #expect(MedicationPlanHistoryText.span(history.revisions[0]) != MedicationPlanHistoryText.span(history.revisions[1]))
    }
}
