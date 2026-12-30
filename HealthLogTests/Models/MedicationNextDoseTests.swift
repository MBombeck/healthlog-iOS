import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// The one rule for the next dose: a dose that is taken or skipped is never
/// it, whatever the list still says.
@Suite("Next dose: a settled dose is never the next one")
struct MedicationNextDoseTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// December 2026 on Berlin's clock.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func medication(
        _ times: [(Int, Int)] = [(20, 0)], cadence: Cadence = .daily, nextDueAt: Date? = nil, overdue: Bool = false,
        lastTakenAt: Date? = nil, todayEventCount: Int? = nil, startsOn: Date? = nil, oneShot: Bool = false, createdAt: Date? = at(1, 0)
    ) -> Medication {
        let clock = times.map { TimeOfDay(hour: $0.0, minute: $0.1) }
        return Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: cadence, timesOfDay: clock, windowStart: clock.first ?? TimeOfDay(hour: 8, minute: 0)
            )]),
            lastTakenAt: lastTakenAt, todayEventCount: todayEventCount, startsOn: startsOn, oneShot: oneShot, createdAt: createdAt,
            nextDueAt: nextDueAt, nextDueOverdue: overdue
        )
    }

    private static func dose(
        _ slot: Date,
        taken: Date? = nil,
        wasTaken: Bool = true,
        extra: Bool = false,
        of id: String = "m1"
    ) -> MedicationSettledDose {
        MedicationSettledDose(medicationId: id, slotAt: slot, takenAt: taken, wasTaken: wasTaken, isExtra: extra)
    }

    private static func next(
        _ medication: Medication, _ doses: [MedicationSettledDose], now: Date, currentDose: ComplianceCurrentDose? = nil, names: Bool = true
    ) -> Date? {
        MedicationNextDose.next(
            medication: medication, currentDose: currentDose, settled: doses, timeZone: berlin, now: now, serverNamesDose: names
        )
    }

    // MARK: - Taken early

    @Test("20:00 taken at 19:20: the next dose is tomorrow, with any answer of the server", arguments: [
        Self.at(25, 20), Self.at(26, 20), nil
    ])
    func takenEarly(nextDueAt: Date?) {
        let now = Self.at(25, 19, 20)
        let done = [Self.dose(Self.at(25, 20), taken: now)]
        #expect(Self.next(Self.medication(nextDueAt: nextDueAt), done, now: now) == Self.at(26, 20))
    }

    @Test("a skip and a dose of another medication: the skip counts, the other one does not")
    func skipped() {
        let now = Self.at(25, 19, 20)
        let list = Self.medication(nextDueAt: Self.at(25, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20), wasTaken: false)], now: now) == Self.at(26, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20), of: "m2")], now: now) == Self.at(25, 20))
    }

    @Test("the server's word stands before the plan of the phone")
    func serverFirst() {
        let now = Self.at(25, 19)
        #expect(Self.next(Self.medication(nextDueAt: Self.at(26, 20)), [], now: now) == Self.at(26, 20))
        #expect(Self.next(Self.medication(), [], now: now) == Self.at(25, 20))
    }

    // MARK: - Several a day

    @Test("three a day: only the dose that is done is passed over")
    func severalADay() {
        let times = [(8, 0), (14, 0), (20, 0)]
        let list = Self.medication(times, nextDueAt: Self.at(25, 14))
        let now = Self.at(25, 13, 30)
        #expect(Self.next(list, [Self.dose(Self.at(25, 14), taken: now)], now: now) == Self.at(25, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 8))], now: now) == Self.at(25, 14))
        let both = [Self.dose(Self.at(25, 14), taken: now), Self.dose(Self.at(25, 20), taken: now)]
        #expect(Self.next(list, both, now: now) == Self.at(26, 8))
    }

    @Test("two doses four minutes apart: one take settles one of them")
    func closeTogether() {
        let list = Self.medication([(20, 0), (20, 4)], nextDueAt: Self.at(25, 20))
        let now = Self.at(25, 19, 20)
        #expect(Self.next(list, [Self.dose(Self.at(25, 20), taken: now)], now: now) == Self.at(25, 20, 4))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20, 4), taken: now)], now: now) == Self.at(25, 20))
    }

    @Test("a slot that moved by a few minutes is still the same dose")
    func drifted() {
        let now = Self.at(25, 19, 20)
        let list = Self.medication(nextDueAt: Self.at(25, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20, 3), taken: now)], now: now) == Self.at(26, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20, 6), taken: now)], now: now) == Self.at(25, 20))
    }

    // MARK: - Extra dose

    @Test("an extra dose stands for no slot, three minutes before it too")
    func extraDose() {
        let list = Self.medication(nextDueAt: Self.at(25, 20))
        for moment in [Self.at(25, 14, 30), Self.at(25, 19, 57)] {
            #expect(Self.next(list, [Self.dose(moment, taken: moment, extra: true)], now: moment) == Self.at(25, 20))
        }
        // Entered for exactly 20:00 it is that dose, as on the server.
        let sharp = Self.dose(Self.at(25, 20), taken: Self.at(25, 20), extra: true)
        #expect(Self.next(list, [sharp], now: Self.at(25, 19, 59)) == Self.at(26, 20))
    }

    @Test("a row filed under the moment of its take names no slot; one the server bound does")
    func extraRow() throws {
        let moment = Self.at(25, 19, 57)
        let row = MedicationIntake(id: "a", medicationId: "m1", scheduledAt: moment, takenAt: moment, status: .taken)
        #expect(try #require(MedicationSettledDose(row: row)).isExtra)
        let bound = MedicationIntake(
            id: "b", medicationId: "m1", scheduledAt: moment, takenAt: moment, status: .taken,
            doseState: ServerDoseState(state: "taken", slotInstant: Self.at(25, 20))
        )
        let settled = try #require(MedicationSettledDose(row: bound))
        #expect(!settled.isExtra)
        #expect(settled.slotAt == Self.at(25, 20))
        #expect(MedicationSettledDose(row: MedicationIntake(id: "c", medicationId: "m1", scheduledAt: moment, status: .pending)) == nil)
    }

    // MARK: - Undo

    @Test("taken back: the slot is the next dose again, also under a list that already moved on")
    func undone() {
        let now = Self.at(25, 19, 25)
        #expect(Self.next(Self.medication(nextDueAt: Self.at(25, 20)), [], now: now) == Self.at(25, 20))
        let moved = Self.medication(nextDueAt: Self.at(26, 20))
        let open = MedicationNextDose.settling(moved, doses: [], openSlots: [Self.at(25, 20)], timeZone: Self.berlin, now: now)
        #expect(open.nextDueAt == Self.at(25, 20))
        // An open row that is itself settled opens nothing.
        let done = MedicationNextDose.settling(
            moved, doses: [Self.dose(Self.at(25, 20), taken: now)], openSlots: [Self.at(25, 20)], timeZone: Self.berlin, now: now
        )
        #expect(done.nextDueAt == Self.at(26, 20))
    }

    // MARK: - Overdue

    @Test("overdue by an old answer: the dose taken since is neither overdue nor next")
    func overdueSettled() {
        let now = Self.at(25, 20, 40)
        let list = Self.medication(nextDueAt: Self.at(25, 20), overdue: true, todayEventCount: 0)
        #expect(Self.next(list, [], now: now) == Self.at(25, 20))
        #expect(MedicationWindowStatus.serverOverdueFallback(medication: list, now: now) == .late)
        let settled = MedicationNextDose.settling(
            list, doses: [Self.dose(Self.at(25, 20), taken: now)], timeZone: Self.berlin, now: now
        )
        #expect(settled.nextDueAt == Self.at(26, 20))
        #expect(!settled.hasOpenOverdueDose)
        #expect(!settled.isServerFlaggedOverdueSlot(Self.at(25, 20)))
        #expect(settled.lastTakenAt == now)
        #expect(settled.todayEventCount == 1)
        // The same slot from today's list and from the slots of other days.
        let twice = MedicationNextDose.settling(
            list, doses: [Self.dose(Self.at(25, 20), taken: now), Self.dose(Self.at(25, 20))], timeZone: Self.berlin, now: now
        )
        #expect(twice.todayEventCount == 1)
        #expect(MedicationWindowStatus.serverOverdueFallback(medication: settled, now: now) == nil)
        #expect(MedicationWindowStatus.reduce(medication: settled, now: now, timeZone: Self.berlin) == nil)
    }

    // MARK: - The server's current dose

    @Test("the current dose of the compliance block is checked as well")
    func currentDoseSettled() {
        let now = Self.at(25, 20, 10)
        let list = Self.medication(nextDueAt: Self.at(25, 20))
        let current = ComplianceCurrentDose(targetAt: Self.at(25, 20))
        #expect(Self.next(list, [], now: now, currentDose: current) == Self.at(25, 20))
        #expect(Self.next(list, [Self.dose(Self.at(25, 20), taken: now)], now: now, currentDose: current) == Self.at(26, 20))
        #expect(Self.next(Self.medication(), [Self.dose(Self.at(25, 20), taken: now)], now: now, currentDose: current) == Self.at(26, 20))
    }

    @Test("a date without the flag stands only until the plan's next dose has come")
    func outdatedDate() {
        let list = Self.medication([(8, 0), (20, 0)], nextDueAt: Self.at(25, 8))
        #expect(Self.next(list, [], now: Self.at(25, 8, 30)) == Self.at(25, 8))
        #expect(Self.next(list, [], now: Self.at(25, 20, 30)) == Self.at(26, 8))
    }

    // MARK: - Other rhythms

    @Test("weekly, taken a day early in the queue: the week after")
    func weekly() {
        // 27 December 2026 is a Sunday.
        let list = Self.medication([(9, 0)], cadence: .weekdays([.sun]), nextDueAt: Self.at(27, 9))
        let now = Self.at(26, 18)
        #expect(Self.next(list, [Self.dose(Self.at(27, 9), taken: now)], now: now) == Self.at(34, 9))
    }

    @Test("every seven days counts on from the take, and from the slot after a skip")
    func rolling() {
        let list = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(20, 9), lastTakenAt: Self.at(13, 9)
        )
        let now = Self.at(18, 18)
        #expect(Self.next(list, [Self.dose(Self.at(20, 9), taken: now)], now: now) == Self.at(25, 9))
        #expect(Self.next(list, [Self.dose(Self.at(20, 9), wasTaken: false)], now: now) == Self.at(27, 9))
        // The server counted from a take this list does not know: its own
        // slot is what the plan goes on from.
        let ahead = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(21, 9), lastTakenAt: Self.at(13, 9)
        )
        #expect(Self.next(ahead, [Self.dose(Self.at(21, 9), wasTaken: false)], now: now) == Self.at(28, 9))
    }

    @Test("every seven days, taken two days late in the queue: the plan counts on from the take, whatever slot it was filed under")
    func rollingLate() {
        let now = Self.at(25, 18)
        let list = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(23, 9), overdue: true, lastTakenAt: Self.at(16, 9)
        )
        #expect(Self.next(list, [], now: now) == Self.at(23, 9))
        // On its slot, on the moment of the tap, and as an extra dose: the server counts from any take.
        for dose in [
            Self.dose(Self.at(23, 9), taken: now), Self.dose(now, taken: now), Self.dose(now, taken: now, extra: true)
        ] {
            #expect(Self.next(list, [dose], now: now) == Self.at(32, 9))
            let settled = MedicationNextDose.settling(list, doses: [dose], timeZone: Self.berlin, now: now)
            #expect(settled.nextDueAt == Self.at(32, 9))
            #expect(!settled.hasOpenOverdueDose)
        }
        // A skip moves nothing, and neither does a take the server counted.
        #expect(Self.next(list, [Self.dose(now, wasTaken: false)], now: now) == Self.at(23, 9))
        #expect(Self.next(list, [Self.dose(Self.at(16, 9), taken: Self.at(16, 9))], now: now) == Self.at(23, 9))
        // A course that starts later: the take belongs to the one before.
        let ahead = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(40, 9), lastTakenAt: Self.at(16, 9), startsOn: Self.at(40, 0)
        )
        #expect(Self.next(ahead, [Self.dose(now, taken: now)], now: now) == Self.at(40, 9))
    }

    @Test("every seven days, never taken, no day it was added: today's dose, before its time and after")
    func rollingWithoutAnchor() {
        let list = Self.medication([(9, 0)], cadence: .rolling(intervalDays: 7), createdAt: nil)
        #expect(Self.next(list, [], now: Self.at(25, 8)) == Self.at(25, 9))
        #expect(Self.next(list, [], now: Self.at(25, 18)) == Self.at(25, 9))
        #expect(Self.next(list, [Self.dose(Self.at(25, 9), wasTaken: false)], now: Self.at(25, 18)) == Self.at(32, 9))
        #expect(Self.next(list, [Self.dose(Self.at(25, 9), taken: Self.at(25, 9))], now: Self.at(25, 18)) == Self.at(32, 9))
        // With a day to count from, a dose whose time has passed stays unnamed, as on the server.
        let added = Self.medication([(9, 0)], cadence: .rolling(intervalDays: 7))
        #expect(Self.next(added, [], now: Self.at(25, 18)) == nil)
    }

    @Test("every seven days, a take entered for days ago: the dose it leaves behind its time is named until it is missed", arguments: [
        Self.at(17, 9), nil
    ])
    func rollingEnteredForLongAgo(listed: Date?) {
        let list = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: listed, overdue: listed != nil, lastTakenAt: Self.at(10, 9)
        )
        let entered = [Self.dose(Self.at(17, 9), taken: Self.at(17, 21))]
        for (now, slot, overdue) in [
            (Self.at(24, 8), Self.at(24, 9), false), (Self.at(24, 9), Self.at(24, 9), false), (Self.at(25, 8), Self.at(24, 9), false),
            (Self.at(25, 18), Self.at(24, 9), true), (Self.at(29, 9), Self.at(24, 9), true), (Self.at(29, 10), Date?.none, false)
        ] {
            #expect(Self.next(list, entered, now: now) == slot, "\(now)")
            let settled = MedicationNextDose.settling(list, doses: entered, timeZone: Self.berlin, now: now, serverNamesDose: true)
            #expect(settled.hasOpenOverdueDose == overdue, "\(now)")
            #expect(Self.next(settled, entered, now: now) == slot, "read twice \(now)")
            // A server before #1641 names it with the flag alone.
            #expect(Self.next(list, entered, now: now, names: false) == slot, "\(now)")
        }
        // Skipped, it is not named, and the course may be over.
        let skipped = entered + [Self.dose(Self.at(24, 9), wasTaken: false)]
        #expect(Self.next(list, skipped, now: Self.at(25, 18)) != Self.at(24, 9))
    }

    @Test("a window of its own ends the time a dose is due; a daily rolling plan has hours")
    func rollingBand() {
        let clock = TimeOfDay(hour: 9, minute: 0)
        let plan = { (days: Int, end: String?) in
            Medication(
                id: "m1", name: "Trulicity", dose: "5 mg",
                schedule: MedicationSchedule(entries: [ScheduleEntry(
                    cadence: .rolling(intervalDays: days), timesOfDay: [clock],
                    windowStart: clock, doseWindows: end.map { [MedicationDoseWindowDTO(timeOfDay: "09:00", start: "08:00", end: $0)] }
                )]),
                lastTakenAt: Self.at(1, 9), createdAt: Self.at(1, 0), nextDueAt: Self.at(8, 9)
            )
        }
        let state = { (medication: Medication, take: Date, now: Date) in
            MedicationNextDose.settling(
                medication, doses: [Self.dose(take, taken: take)], timeZone: Self.berlin, now: now, serverNamesDose: true
            )
        }
        #expect(!state(plan(7, nil), Self.at(17, 9), Self.at(24, 12)).hasOpenOverdueDose)
        #expect(state(plan(7, "11:00"), Self.at(17, 9), Self.at(24, 12)).hasOpenOverdueDose)
        #expect(state(plan(7, "11:00"), Self.at(17, 9), Self.at(28, 11, 1)).nextDueAt == nil)
        #expect(!state(plan(1, nil), Self.at(23, 9), Self.at(24, 10)).hasOpenOverdueDose)
        #expect(state(plan(1, nil), Self.at(23, 9), Self.at(24, 13)).hasOpenOverdueDose)
        #expect(state(plan(1, nil), Self.at(23, 9), Self.at(24, 13, 1)).nextDueAt == nil)
    }

    /// The take of the 23rd is being deleted, the list still counts on from it.
    @Test("every seven days, the last take is being deleted: its dose is due, then overdue, until it is missed", arguments: [true, false])
    func rollingReopened(names: Bool) {
        let list = Self.medication(
            [(9, 0)], cadence: .rolling(intervalDays: 7), nextDueAt: Self.at(31, 9), lastTakenAt: Self.at(24, 18)
        )
        let settled = { (now: Date, doses: [MedicationSettledDose]) in
            MedicationNextDose.settling(
                list, doses: doses, reopened: [Self.at(23, 9)], timeZone: Self.berlin, now: now, serverNamesDose: names
            )
        }
        for (now, slot, overdue) in [
            (Self.at(23, 20), Self.at(23, 9), !names), (Self.at(24, 19), Self.at(23, 9), true), (Self.at(28, 9), Self.at(23, 9), true),
            (Self.at(28, 9, 1), Self.at(31, 9), false)
        ] {
            let medication = settled(now, [])
            #expect(medication.nextDueAt == slot, "\(now)")
            #expect(medication.hasOpenOverdueDose == overdue, "\(now)")
            #expect(Self.next(medication, [], now: now, names: names) == slot, "\(now)")
        }
        // Taken again meanwhile: seven days from there.
        #expect(settled(Self.at(25, 12), [Self.dose(Self.at(23, 9), taken: Self.at(25, 11))]).nextDueAt == Self.at(32, 9))
    }

    @Test("a dose a later take has moved past is not owed again, and one off the plan's clock is none")
    func rollingNotReopened() {
        let every = { (days: Int, last: Date) in
            Self.medication([(9, 0)], cadence: .rolling(intervalDays: days), nextDueAt: Self.at(30, 9), lastTakenAt: last)
        }
        let owed = { MedicationNextDose.isStillOwed(Self.at(20, 9), of: $0, timeZone: Self.berlin, now: $1) }
        #expect(owed(every(2, Self.at(20, 10)), Self.at(22, 9)))
        #expect(!owed(every(2, Self.at(22, 9)), Self.at(22, 12)), "the dose of the 22nd is taken")
        #expect(owed(every(1, Self.at(20, 10)), Self.at(20, 13)))
        #expect(!owed(every(1, Self.at(20, 10)), Self.at(20, 13, 1)))
        #expect(!owed(Self.medication([(9, 0)], lastTakenAt: Self.at(20, 10)), Self.at(20, 10)), "a daily plan is no rolling one")
        let clock = { MedicationNextDose.isOnRollingClock($0, of: every(7, Self.at(20, 9)), timeZone: Self.berlin) }
        #expect(clock(Self.at(23, 9)))
        #expect(!clock(Self.at(23, 8, 57)))
    }

    @Test("a single dose that is taken has no next one")
    func single() {
        let now = Self.at(25, 19, 20)
        let list = Self.medication(nextDueAt: Self.at(25, 20), oneShot: true)
        #expect(Self.next(list, [Self.dose(Self.at(25, 20), taken: now)], now: now) == nil)
    }
}
