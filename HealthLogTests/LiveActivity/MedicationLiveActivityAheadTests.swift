import Foundation
@testable import HealthLog
import Testing

/// #321: the one dose handed to iOS ahead of time. A dose is never planned
/// twice, never at another time than its own, and never once it is taken.
@Suite("The next dose's Live Activity is planned ahead")
struct MedicationLiveActivityAheadTests {
    private typealias Plan = MedicationLiveActivityPlan

    private static let calendar = MedicationLiveActivityPlan.calendar(in: TimeZone(identifier: "Europe/Berlin") ?? .gmt)

    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute)))
    }

    private static func med(
        _ id: String = "a",
        times: [Int] = [8, 20],
        notifications: Bool = true,
        active: Bool = true,
        createdAt: Date? = nil,
        nextDueAt: Date? = nil,
        schedule: MedicationSchedule? = nil
    ) -> Medication {
        Medication(
            id: id,
            name: "Name \(id)",
            dose: "5 mg",
            schedule: schedule ?? MedicationSchedule(times: times.map { TimeOfDay(hour: $0, minute: 0) }),
            notificationsEnabled: notifications,
            active: active,
            createdAt: createdAt,
            nextDueAt: nextDueAt
        )
    }

    private static func ahead(
        _ medications: [Medication],
        intakes: [MedicationIntake] = [],
        resolved: [MedicationReminderCompletion.ResolvedSlot] = [],
        now: Date,
        device: TimeZone? = nil,
        enabled: (String) -> Bool = { _ in true }
    ) -> Plan.Ahead {
        Plan.ahead(
            open: Plan.openDosesAhead(
                medications: medications, intakes: intakes, resolvedSlots: resolved, now: now,
                calendar: calendar, deviceTimeZone: device ?? calendar.timeZone, isLiveActivityEnabled: enabled
            ),
            surfaced: Plan.doseToSurface(
                medications: medications, intakes: intakes, now: now, calendar: calendar,
                isLiveActivityEnabled: enabled, serverDoseState: false
            )
        )
    }

    private static func taken(_ id: String, _ slot: Date) -> MedicationIntake {
        MedicationIntake(id: "\(id)-\(slot)", medicationId: id, scheduledAt: slot, takenAt: slot, status: .taken)
    }

    // MARK: - Which dose

    @Test("in the middle of the day the evening dose is planned at its own time")
    func plansNextDose() throws {
        let now = try Self.at(1, 13)
        let ahead = try Self.ahead([Self.med()], intakes: [Self.taken("a", Self.at(1, 8))], now: now)
        #expect(ahead.surfaced == nil)
        #expect(try ahead.next?.scheduledFireDate == Self.at(1, 20))
    }

    @Test("after the evening dose tomorrow's morning dose is planned")
    func plansTomorrow() throws {
        let now = try Self.at(1, 20, 5)
        let intakes = try [Self.taken("a", Self.at(1, 8)), Self.taken("a", Self.at(1, 20))]
        #expect(try Self.ahead([Self.med()], intakes: intakes, now: now).next?.scheduledFireDate == Self.at(2, 8))
    }

    @Test("a dose taken before its time is never planned")
    func takenEarlyIsSkipped() throws {
        let now = try Self.at(1, 13)
        let intakes = try [Self.taken("a", Self.at(1, 8)), Self.taken("a", Self.at(1, 20))]
        #expect(try Self.ahead([Self.med()], intakes: intakes, now: now).next?.scheduledFireDate == Self.at(2, 8))
    }

    @Test("a slot of tomorrow the planners know as taken is left out")
    func resolvedBeyondTodayIsSkipped() throws {
        let now = try Self.at(1, 21)
        let slots = try [MedicationReminderCompletion.ResolvedSlot(medicationId: "a", scheduledAt: Self.at(2, 8))]
        #expect(try Self.ahead([Self.med()], resolved: slots, now: now).next?.scheduledFireDate == Self.at(2, 20))
    }

    @Test("while a dose owns the Lock Screen the one after it is planned, not itself")
    func surfacedIsNotPlannedAgain() throws {
        let now = try Self.at(1, 7)
        let ahead = Self.ahead([Self.med()], now: now)
        #expect(try ahead.surfaced?.scheduledFireDate == Self.at(1, 8))
        #expect(try ahead.next?.scheduledFireDate == Self.at(1, 20))
    }

    @Test("a second medication of the same minute gets no Activity beside the surfaced one")
    func sameMinute() throws {
        let now = try Self.at(1, 7)
        let ahead = Self.ahead([Self.med("a", times: [8]), Self.med("b", times: [8, 12])], now: now)
        #expect(ahead.surfaced?.medicationId == "a")
        #expect(ahead.next?.medicationId == "b")
        #expect(try ahead.next?.scheduledFireDate == Self.at(1, 12))
    }

    @Test("nothing is planned before the instant the server names")
    func serverNamesLater() throws {
        let now = try Self.at(1, 13)
        let medication = try Self.med(nextDueAt: Self.at(2, 8))
        #expect(try Self.ahead([medication], now: now).next?.scheduledFireDate == Self.at(2, 8))
        let weekLater = try Self.med(nextDueAt: Self.at(8, 8))
        #expect(Self.ahead([weekLater], now: now).next == nil)
    }

    @Test("on another clock than the account's nothing is planned: the reminder rings hours away")
    func otherClock() throws {
        let now = try Self.at(1, 13)
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        let away = Self.ahead([Self.med()], now: now, device: newYork)
        #expect(away.next == nil && away.open.isEmpty, "8:00 in Berlin is 2:00 at night there")
        // Another name for the same clock is no other clock.
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        #expect(try Self.ahead([Self.med()], now: now, device: paris).next?.scheduledFireDate == Self.at(1, 20))
    }

    @Test("a rule the app reads only in part plans nothing")
    func unreadRule() throws {
        let row = MedicationScheduleDTO(
            windowStart: "20:00", timesOfDay: ["20:00"], rrule: "FREQ=DAILY;INTERVAL=3", scheduleType: .scheduled
        )
        let schedule = MedicationSchedule(entries: [ScheduleEntry.fromDTO(row, oneShot: false)])
        #expect(try Self.ahead([Self.med(schedule: schedule)], now: Self.at(1, 13)).open.isEmpty)
    }

    @Test("no reminder, no Activity: switched off, paused, not opted in, as needed")
    func gates() throws {
        let now = try Self.at(1, 13)
        #expect(Self.ahead([Self.med(notifications: false)], now: now).next == nil)
        #expect(Self.ahead([Self.med(active: false)], now: now).next == nil)
        #expect(Self.ahead([Self.med()], now: now, enabled: { _ in false }).next == nil)
        #expect(Self.ahead([Self.med(schedule: MedicationSchedule(entries: []))], now: now).next == nil)
    }

    @Test("a weekly dose further away than the horizon is not planned yet")
    func horizon() throws {
        let weekly = MedicationSchedule(entries: [ScheduleEntry(
            cadence: .weekdays([.fri]), timesOfDay: [TimeOfDay(hour: 8, minute: 0)], windowStart: TimeOfDay(hour: 8, minute: 0)
        )])
        // 1 June 2026 is a Monday.
        #expect(try Self.ahead([Self.med(schedule: weekly)], now: Self.at(1, 13)).next == nil)
        #expect(try Self.ahead([Self.med(schedule: weekly)], now: Self.at(4, 13)).next?.scheduledFireDate == Self.at(5, 8))
    }

    @Test("rows with their own rhythm: the weekend time is planned on the weekend only")
    func mixedRows() throws {
        let schedule = MedicationSchedule(entries: [
            ScheduleEntry(
                cadence: .weekdays([.mon, .tue, .wed, .thu, .fri]),
                timesOfDay: [TimeOfDay(hour: 7, minute: 0)], windowStart: TimeOfDay(hour: 7, minute: 0)
            ),
            ScheduleEntry(
                cadence: .weekdays([.sat, .sun]),
                timesOfDay: [TimeOfDay(hour: 9, minute: 0)], windowStart: TimeOfDay(hour: 9, minute: 0)
            )
        ])
        #expect(try Self.ahead([Self.med(schedule: schedule)], now: Self.at(4, 13)).next?.scheduledFireDate == Self.at(5, 7))
        #expect(try Self.ahead([Self.med(schedule: schedule)], now: Self.at(5, 13)).next?.scheduledFireDate == Self.at(6, 9))
    }

    // MARK: - What happens to what iOS holds

    private static func shown(_ id: String, _ slot: Date, dose: String = "5 mg") -> Plan.Shown {
        Plan.Shown(medicationId: id, slot: slot, name: "Name \(id)", dose: dose)
    }

    private static func decide(
        _ planned: [Plan.Planned],
        next: Plan.Shown? = nil,
        surfaced: Plan.Shown? = nil,
        surfacedRuns: Bool = false,
        open: [Plan.Shown] = [],
        mayPlan: Bool = true
    ) -> Plan.AheadDecision {
        Plan.aheadDecision(
            planned: planned, next: next, surfaced: surfaced, surfacedRuns: surfacedRuns, open: open, mayPlan: mayPlan
        )
    }

    @Test("nothing planned yet: request once; planned already: leave it")
    func requestsOnce() throws {
        let evening = try Self.shown("a", Self.at(1, 20))
        #expect(Self.decide([], next: evening) == .init(end: [], requests: true))
        #expect(Self.decide([.init(id: "1", shown: evening)], next: evening) == .init(end: [], requests: false))
        #expect(
            Self.decide([.init(id: "1", shown: evening), .init(id: "2", shown: evening)], next: evening)
                == .init(end: ["2"], requests: false)
        )
    }

    @Test("taken, moved or with another dose: the old one goes before the new one comes")
    func replaces() throws {
        let evening = try Self.shown("a", Self.at(1, 20))
        let later = try Self.shown("a", Self.at(1, 21))
        let stronger = try Self.shown("a", Self.at(1, 20), dose: "10 mg")
        let planned = [Plan.Planned(id: "1", shown: evening)]
        #expect(Self.decide(planned, next: later) == .init(end: ["1"], requests: true))
        #expect(Self.decide(planned, next: stronger) == .init(end: ["1"], requests: true))
        #expect(Self.decide(planned) == .init(end: ["1"], requests: false), "signed out or nothing due: it goes")
    }

    @Test("the surfaced dose keeps its planned Activity until one runs")
    func surfacedHandsOver() throws {
        let morning = try Self.shown("a", Self.at(1, 8))
        let evening = try Self.shown("a", Self.at(1, 20))
        let planned = [Plan.Planned(id: "1", shown: morning)]
        #expect(Self.decide(planned, next: evening, surfaced: morning) == .init(end: [], requests: true))
        #expect(Self.decide(planned, next: evening, surfaced: morning, surfacedRuns: true) == .init(end: ["1"], requests: true))
    }

    @Test("still open but no longer next: replaced after the request, not before it")
    func replacesOpenDose() throws {
        let evening = try Self.shown("a", Self.at(1, 20))
        let earlier = try Self.shown("b", Self.at(1, 18))
        let planned = [Plan.Planned(id: "1", shown: evening)]
        #expect(Self.decide(planned, next: earlier, open: [earlier, evening]) == .init(requests: true, replaced: ["1"]))
        #expect(
            Self.decide(planned + [.init(id: "2", shown: earlier)], next: earlier, open: [earlier, evening])
                == .init(end: ["1"], requests: false),
            "the earlier one is planned already: the other goes at once"
        )
    }

    @Test("a wake without a confirmed dose state takes back and plans nothing")
    func removesOnly() throws {
        let evening = try Self.shown("a", Self.at(1, 20))
        let tomorrow = try Self.shown("a", Self.at(2, 8))
        let planned = [Plan.Planned(id: "1", shown: evening)]
        #expect(Self.decide(planned, next: tomorrow, open: [evening, tomorrow], mayPlan: false) == .init())
        #expect(Self.decide(planned, next: tomorrow, open: [tomorrow], mayPlan: false) == .init(end: ["1"], requests: false))
    }
}
