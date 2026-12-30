import Foundation
@testable import HealthLog
import Testing

/// **A dose of another day taken ahead of time and taken back rings again.**
/// Today's list never names it, so its reminder stayed silent for good.
@Suite("Reminders of a dose taken ahead of its day")
struct ReminderAheadTests {
    private typealias Resolved = MedicationReminderCompletion.ResolvedSlot
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    private static let clock = MedicationReminderClock(home: berlin)

    /// December 2026; the 5th is a Saturday.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static let evening = at(5, 21)
    private static let slot = at(6, 8)

    private static func medication(
        _ cadence: Cadence,
        id: String = "m1",
        hour: Int = 8,
        reminds: Bool = true,
        ends: Bool = true
    ) -> Medication {
        Medication(
            id: id, name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: cadence, timesOfDay: [TimeOfDay(hour: hour, minute: 0)], windowStart: TimeOfDay(hour: hour, minute: 0)
            )]),
            notificationsEnabled: reminds, active: true, startsOn: at(1, 0), endsOn: ends ? at(20, 0) : nil, createdAt: at(1, 0)
        )
    }

    private static func known(
        _ medication: Medication, resolved: [Resolved] = [], done: [Resolved]? = nil, today: [MedicationIntake] = [],
        opensFrom: Date? = at(6, 0)
    ) -> MedicationReminderReopen.Known {
        .init(today: today, resolved: resolved, done: done ?? resolved, medications: [medication], opensFrom: opensFrom)
    }

    private static func desk(_ medication: Medication) -> ReminderDesk {
        ReminderDesk(medications: [medication], now: evening, clock: clock)
    }

    private static let taken = Resolved(medicationId: "m1", scheduledAt: slot, wasTaken: true)

    @Test("tomorrow's dose taken tonight is silent, taken back it rings once, taken again it is silent", arguments: [
        Cadence.daily, .weekdays([.sun])
    ])
    func takenAndTakenBack(cadence: Cadence) {
        let medication = Self.medication(cadence), desk = Self.desk(medication)
        #expect(desk.rings("m1", at: Self.slot) == 1)
        for _ in 0 ..< 2 {
            desk.pass(Self.known(medication, resolved: [Self.taken]), now: Self.evening)
            #expect(desk.rings("m1", at: Self.slot) == 0)
            desk.pass(Self.known(medication), now: Self.evening)
            desk.pass(Self.known(medication), now: Self.evening)
            #expect(desk.rings("m1", at: Self.slot) == 1)
        }
        #expect(desk.rings("m1", at: Self.at(13, 8)) == 1, "the week after rings as planned")
    }

    @Test("a take only the ledger still knows does not ring again")
    func ledgerKnows() {
        let medication = Self.medication(.daily), desk = Self.desk(medication)
        desk.pass(Self.known(medication, resolved: [Self.taken]), now: Self.evening)
        desk.pass(Self.known(medication, done: [Self.taken]), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 0)
    }

    @Test("a process that knows too little opens nothing, the next one does")
    func knowsTooLittle() {
        let medication = Self.medication(.daily), desk = Self.desk(medication)
        desk.pass(Self.known(medication, resolved: [Self.taken]), now: Self.evening)
        desk.pass(Self.known(medication, opensFrom: nil), now: Self.evening)
        desk.pass(.init(opensFrom: Self.at(6, 0)), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 0)
        desk.pass(Self.known(medication), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    @Test("today's dose without a row opens against today's list only")
    func todayWithoutRow() {
        let medication = Self.medication(.daily, hour: 23), desk = Self.desk(medication), slot = Self.at(5, 23)
        let row = MedicationIntake(id: "r", medicationId: "m1", scheduledAt: slot, takenAt: Self.evening, status: .taken)
        desk.pass(Self.known(medication, resolved: MedicationReminderCompletion.resolvedSlots(in: [row]), today: [row]), now: Self.evening)
        #expect(desk.rings("m1", at: slot) == 0)
        desk.pass(Self.known(medication), now: Self.evening)
        #expect(desk.rings("m1", at: slot) == 0, "a start without today's list knows nothing about it")
        desk.pass(Self.known(medication, opensFrom: Self.at(4, 21)), now: Self.evening)
        #expect(desk.rings("m1", at: slot) == 1)
    }

    @Test("a dose the plan no longer has, one that is not reminded of and one whose time is over stay quiet")
    func staysQuiet() {
        let medication = Self.medication(.daily)
        for (other, now) in [
            (Self.medication(.daily, hour: 9), Self.evening), (Self.medication(.daily, id: "m2"), Self.evening),
            (medication, Self.at(6, 8, 1))
        ] {
            let desk = Self.desk(medication)
            desk.pass(Self.known(medication, resolved: [Self.taken]), now: Self.evening)
            desk.pass(Self.known(other), now: now)
            #expect(desk.rings("m1", at: Self.slot) == 0)
        }
    }

    @Test("every seven days, taken early and deleted: it rings again although the list still counts from the take")
    func rollingTakenBack() {
        let plan = { (last: Date, due: Date) in
            Medication(
                id: "m1", name: "Trulicity", dose: "5 mg",
                schedule: MedicationSchedule(entries: [ScheduleEntry(
                    cadence: .rolling(intervalDays: 7), timesOfDay: [TimeOfDay(hour: 8, minute: 0)], windowStart: TimeOfDay(
                        hour: 8,
                        minute: 0
                    )
                )]),
                lastTakenAt: last, notificationsEnabled: true, active: true, nextDueAt: due
            )
        }
        let desk = Self.desk(plan(Self.at(-1, 8), Self.slot))
        #expect(desk.rings("m1", at: Self.slot) == 1)
        desk.pass(Self.known(plan(Self.evening, Self.at(12, 8)), resolved: [Self.taken]), now: Self.evening)
        desk.pass(Self.known(plan(Self.evening, Self.at(12, 8))), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 0, "nothing names it yet")
        desk.pass(Self.known(plan(Self.evening, Self.slot)), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    @Test("an extra dose minutes before the slot silences nothing")
    func extraDose() {
        let medication = Self.medication(.daily), desk = Self.desk(medication)
        let extra = Resolved(medicationId: "m1", scheduledAt: Self.slot.addingTimeInterval(-180), wasTaken: true, isExtra: true)
        desk.pass(Self.known(medication, resolved: [extra]), now: Self.evening)
        desk.pass(Self.known(medication), now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    // MARK: - One dose, one reminder

    /// Every seven days at eight, counted from the last intake.
    private static func rolling(last: Date, due: Date) -> Medication {
        let eight = TimeOfDay(hour: 8, minute: 0)
        return Medication(
            id: "m1", name: "Trulicity", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .rolling(intervalDays: 7), timesOfDay: [eight], windowStart: eight
            )]),
            lastTakenAt: last, notificationsEnabled: true, active: true, nextDueAt: due
        )
    }

    @Test("a plan that counts from the last intake is planned anew: the dose taken back rings once")
    func rollingRingsOnce() {
        let before = Self.rolling(last: Self.at(-1, 8), due: Self.slot), after = Self.rolling(last: Self.evening, due: Self.at(12, 8))
        let desk = Self.desk(before)
        desk.pass(Self.known(before, resolved: [Self.taken]), now: Self.evening)
        desk.replan([after], now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 0)
        desk.pass(Self.known(before), now: Self.evening)
        desk.replan([before], now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 2, "the one-off and the new task")
        desk.settle(now: Self.evening, held: false)
        #expect(desk.oneOffs.count == 1, "nothing steps back for a task without a notification")
        desk.settle(now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
        // Taken and taken back once more.
        desk.pass(Self.known(before, resolved: [Self.taken]), now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 0)
        desk.pass(Self.known(before), now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    @Test("the new task goes away again: the one-off comes back")
    func returnsWhenTheTaskGoes() {
        let before = Self.rolling(last: Self.at(-1, 8), due: Self.slot), after = Self.rolling(last: Self.evening, due: Self.at(12, 8))
        let desk = Self.desk(before)
        desk.pass(Self.known(before, resolved: [Self.taken]), now: Self.evening)
        desk.replan([after], now: Self.evening)
        desk.pass(Self.known(before), now: Self.evening)
        desk.replan([before], now: Self.evening)
        desk.setAlarms([], now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.oneOffs.isEmpty)
        desk.replan([after], now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    @Test("critical alarms: a dose taken back rings once, today and on another day", arguments: [
        Cadence.daily, .weekdays([.sat, .sun])
    ], [5, 6])
    func alarmRingsOnce(cadence: Cadence, day: Int) {
        let medication = Self.medication(cadence, hour: 23, ends: false), slot = Self.at(day, 23), desk = Self.desk(medication)
        let taken = Resolved(medicationId: "m1", scheduledAt: slot, wasTaken: true)
        let opensFrom = Self.at(4, 21)
        desk.setAlarms([medication], now: Self.evening)
        #expect(desk.rings("m1", at: slot) == 1)
        for _ in 0 ..< 2 {
            desk.pass(Self.known(medication, resolved: [taken], opensFrom: opensFrom), now: Self.evening)
            desk.setAlarms([medication], resolved: [taken], now: Self.evening)
            desk.settle(now: Self.evening)
            #expect(desk.rings("m1", at: slot) == 0)
            desk.pass(Self.known(medication, opensFrom: opensFrom), now: Self.evening)
            desk.setAlarms([medication], now: Self.evening)
            desk.settle(now: Self.evening)
            #expect(desk.rings("m1", at: slot) == 1)
            #expect(desk.oneOffs.isEmpty)
        }
    }

    @Test("a critical alarm that was not set, or is switched off later, never leaves the dose without a reminder")
    func alarmMissing() {
        let medication = Self.medication(.daily), desk = Self.desk(medication)
        desk.pass(Self.known(medication, resolved: [Self.taken]), now: Self.evening)
        desk.pass(Self.known(medication), now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1, "nobody knows the alarms yet")
        desk.setAlarms([], now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
        desk.setAlarms([medication], now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.oneOffs.isEmpty)
        #expect(desk.rings("m1", at: Self.slot) == 1)
        desk.setAlarms([], now: Self.evening)
        desk.settle(now: Self.evening)
        #expect(desk.rings("m1", at: Self.slot) == 1)
    }

    /// Every fourteen days: only the next dose has an alarm, the one after it
    /// gets its own when that has rung.
    @Test("a single critical alarm covers its own dose and no later one")
    func singleAlarm() {
        let medication = Self.medication(.rolling(intervalDays: 7)), desk = Self.desk(medication)
        let armed = Set([Self.slot, Self.at(13, 8)].map { MedicationReminderReopen.Slot(medicationId: "m1", scheduledAt: $0) })
        desk.setAlarms([], now: Self.evening)
        let change = MedicationReminderCover.check(
            armed: armed, covered: [],
            others: .init(alarms: ["m1": [.fixed(at: Self.slot, slot: Self.slot)]]), now: Self.evening, clock: Self.clock
        )
        #expect(change.withdraw.map(\.scheduledAt) == [Self.slot])
        #expect(change.covered.count == 1)
    }

    @Test("another medication's reminder at the same time covers nothing")
    func otherMedication() {
        let slot = MedicationReminderReopen.Slot(medicationId: "m1", scheduledAt: Self.slot)
        func covers(_ id: String) -> Bool? {
            let event = MedicationReminderCompletion.ReminderEvent(index: 0, medicationId: id, start: Self.slot, plannedSlot: Self.slot)
            return MedicationReminderCover.rings(for: slot, others: .init(events: [event], alarms: [:]), clock: Self.clock)
        }
        #expect(covers("m1") == true)
        #expect(covers("m2") == false)
    }

    @Test("abroad the alarm of another dose of the medication covers nothing")
    func alarmAbroad() throws {
        let abroad = try MedicationReminderClock(account: Self.berlin, device: #require(TimeZone(identifier: "Asia/Bangkok")))
        let slot = MedicationReminderReopen.Slot(medicationId: "m1", scheduledAt: Self.slot)
        func covers(_ hour: Int, _ days: [Weekday] = []) -> Bool? {
            MedicationReminderCover.rings(
                for: slot, others: .init(alarms: ["m1": [.weekly(.init(hour: hour, minute: 0, weekdays: days))]]), clock: abroad
            )
        }
        #expect(covers(8) == true)
        #expect(covers(14) == false)
        #expect(covers(8, [.sun]) == true)
        #expect(covers(8, [.mon]) == false)
    }

    @Test("a slot noted before a restart is stored with the time it was noted")
    func noteIsKept() throws {
        var slot = Self.taken
        slot.notedAt = Self.evening
        let read = try JSONDecoder().decode(Resolved.self, from: JSONEncoder().encode(slot))
        #expect(read.notedAt == Self.evening)
        #expect(try JSONDecoder().decode(Resolved.self, from: JSONEncoder().encode(Self.taken)).notedAt == nil)
    }
}
