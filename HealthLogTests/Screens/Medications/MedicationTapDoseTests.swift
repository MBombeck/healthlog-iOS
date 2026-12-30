import Foundation
@testable import HealthLog
import Testing

/// "Taken" without a time belongs to the open dose nearest to now, over
/// midnight too, and never quietly to one hours ahead.
@Suite("Which dose a tap means")
struct MedicationTapDoseTests {
    private static let berlin: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()

    private static func at(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        berlin.date(from: DateComponents(
            year: month < 6 ? 2027 : 2026, month: month, day: day, hour: hour, minute: minute
        )) ?? .distantPast
    }

    private static func row(_ slot: Date, _ status: IntakeStatus = .pending, state: String? = nil) -> MedicationIntake {
        MedicationIntake(
            id: "\(Int(slot.timeIntervalSince1970))", medicationId: "m1", scheduledAt: slot, status: status,
            doseState: state.map { ServerDoseState(state: $0, slotInstant: slot) }
        )
    }

    private static func tap(_ rows: [MedicationIntake], now: Date) -> MedicationTapDose {
        MedicationTapDose.resolve(medicationId: "m1", rows: rows, now: now)
    }

    @Test("00:10, daily 23:30: last evening's dose; once that is done, tonight's is asked about")
    func pastMidnight() {
        let late = Self.row(Self.at(12, 24, 23, 30)), tonight = Self.row(Self.at(12, 25, 23, 30))
        let now = Self.at(12, 25, 0, 10)
        #expect(Self.tap([tonight, late], now: now) == .dose(late))
        #expect(Self.tap([tonight], now: now) == .ask(tonight))
        #expect(Self.tap([tonight, Self.row(late.scheduledAt, .taken)], now: now) == .ask(tonight))
    }

    @Test("22:00 open and 08:00 to come: each in its time, neither at half past one")
    func eveningAndMorning() {
        let evening = Self.row(Self.at(12, 24, 22)), morning = Self.row(Self.at(12, 25, 8))
        let rows = [evening, morning]
        #expect(Self.tap(rows, now: Self.at(12, 25, 0, 10)) == .dose(evening))
        #expect(Self.tap(rows, now: Self.at(12, 25, 7, 30)) == .dose(morning))
        // The evening's window has closed; the day's rows no longer hold it.
        #expect(Self.tap([morning], now: Self.at(12, 25, 1, 30)) == .ask(morning))
    }

    @Test("a forgotten dose goes first until the next one is due itself and nearer")
    func forgotten() {
        let morning = Self.row(Self.at(12, 25, 8)), noon = Self.row(Self.at(12, 25, 12)), later = Self.row(Self.at(12, 25, 14))
        #expect(Self.tap([noon, morning], now: Self.at(12, 25, 10, 30)) == .dose(morning))
        #expect(Self.tap([noon, morning], now: Self.at(12, 25, 11, 5)) == .dose(noon))
        #expect(Self.tap([noon, morning], now: Self.at(12, 25, 11, 30)) == .dose(noon))
        #expect(Self.tap([later, morning], now: Self.at(12, 25, 11, 30)) == .dose(morning))
        // Exactly an hour ahead is due; a minute more is not.
        #expect(Self.tap([noon, morning], now: Self.at(12, 25, 11)) == .dose(noon))
        #expect(Self.tap([noon, morning], now: Self.at(12, 25, 10, 59)) == .dose(morning))
        // Due as well, but further off than the one just missed.
        let close = Self.row(Self.at(12, 25, 9))
        #expect(Self.tap([close, morning], now: Self.at(12, 25, 8, 10)) == .dose(morning))
    }

    @Test("of several that are due the latest; late with nothing in reach as before")
    func latestDue() {
        let rows = [8, 12, 20].map { Self.row(Self.at(12, 25, $0)) }
        #expect(Self.tap(rows, now: Self.at(12, 25, 13)) == .dose(rows[1]))
        #expect(Self.tap([rows[0]], now: Self.at(12, 25, 15)) == .dose(rows[0]))
    }

    @Test("22:00 of last evening open, 08:00 to come, at 07:30: the morning's")
    func openEveningAtHalfPastSeven() {
        let evening = Self.row(Self.at(12, 24, 22)), morning = Self.row(Self.at(12, 25, 8))
        #expect(Self.tap([evening, morning], now: Self.at(12, 25, 7, 30)) == .dose(morning))
    }

    @Test("5:59 ahead is meant, 6:01 is asked about, in the form and in a write alike")
    func sixHours() {
        let evening = Self.row(Self.at(12, 25, 20))
        let near = Self.at(12, 25, 14, 1), far = Self.at(12, 25, 13, 59)
        #expect(Self.tap([evening], now: near) == .dose(evening))
        #expect(Self.tap([evening], now: far) == .ask(evening))
        #expect(DoseTakeRule.binding(slot: evening.scheduledAt, takenAt: near) == .pinned)
        #expect(DoseTakeRule.binding(slot: evening.scheduledAt, takenAt: far) == .extraDose)
        let slots = [IntakeSlotAttribution.DaySlot(instant: evening.scheduledAt, time: TimeOfDay(hour: 20, minute: 0))]
        let form = { IntakeSlotAttribution.resolve(takenAt: $0, daySlots: slots, skipped: false, countNear: true).forceSlotInstant }
        #expect(form(near) == evening.scheduledAt)
        #expect(form(far) == nil)
    }

    @Test("the dose a page names is recorded up to six hours ahead, asked about beyond; a snooze is never asked about")
    func asks() {
        let evening = Self.row(Self.at(12, 25, 20))
        let near = Self.at(12, 25, 14, 1), far = Self.at(12, 25, 13, 59)
        for status in [IntakeStatus.taken, .skipped] {
            #expect(MedicationTapDose.asks(about: evening, status, now: far))
            #expect(!MedicationTapDose.asks(about: evening, status, now: near))
            #expect(!MedicationTapDose.asks(about: evening, status, now: Self.at(12, 25, 22)))
        }
        #expect(!MedicationTapDose.asks(about: evening, .snoozed, now: far))
    }

    @Test("today is done: tomorrow's is recorded up to six hours ahead, named with its day, and asked about beyond")
    func overMidnight() throws {
        let berlin = Self.berlin.timeZone, morning = Self.at(12, 26, 5), evening = Self.row(Self.at(12, 25, 21), .taken)
        let clock = [TimeOfDay(hour: 5, minute: 0), TimeOfDay(hour: 21, minute: 0)]
        let medication = Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: .daily, timesOfDay: clock, windowStart: clock[0])]),
            createdAt: Self.at(12, 1, 0)
        )
        func tap(_ now: Date, _ rows: [MedicationIntake], also: [MedicationSettledDose] = []) -> MedicationTapDose {
            let tomorrow = MedicationTapDose.comingAfterToday(
                medication, doses: rows, settled: rows.compactMap(MedicationSettledDose.init(row:)) + also, timeZone: berlin, now: now
            )
            return Self.tap(rows + [tomorrow].compactMap(\.self), now: now)
        }
        let near = Self.at(12, 25, 23, 1), far = Self.at(12, 25, 22, 59)
        let recorded = try #require(tap(near, [evening]).recorded)
        #expect(recorded.scheduledAt == morning)
        #expect(recorded.id == MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: morning))
        #expect(MedicationTapDose.words(for: morning, now: near, calendar: Self.berlin).contains(HLDateFormat.dayMonth(morning)))
        guard case let .ask(asked) = tap(far, [evening]) else {
            Issue.record("a dose more than six hours ahead is asked about")
            return
        }
        #expect(asked.scheduledAt == morning)
        // A day without a dose of its own names none further ahead.
        #expect(tap(far, []) == .none)
        // Taken already: the one after it, and that is far ahead.
        let done = MedicationSettledDose(medicationId: "m1", slotAt: morning, takenAt: near)
        #expect(tap(near, [evening], also: [done]).recorded == nil)
        #expect(tap(near, [evening], also: [done]).named?.scheduledAt == Self.at(12, 26, 21))
    }

    @Test("00:00 and 12:00, noon still open: 23:50 means midnight's dose, 22:50 the noon's; the form says the same")
    func dueAtMidnight() {
        let zone = Self.berlin.timeZone, midnight = Self.at(12, 26, 0), noon = Self.row(Self.at(12, 25, 12))
        let rows = [Self.row(Self.at(12, 25, 0), .taken), noon]
        let clock = [TimeOfDay(hour: 0, minute: 0), TimeOfDay(hour: 12, minute: 0)]
        let medication = Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: .daily, timesOfDay: clock, windowStart: clock[0])]),
            createdAt: Self.at(12, 1, 0), nextDueAt: noon.scheduledAt, nextDueOverdue: true
        )
        let slots = [noon.scheduledAt, midnight].map { slot in
            IntakeSlotAttribution.DaySlot(instant: slot, time: slot == midnight ? clock[0] : clock[1])
        }
        for (now, meant) in [
            (Self.at(12, 25, 23, 50), midnight), (Self.at(12, 25, 23), midnight), (Self.at(12, 25, 22, 50), noon.scheduledAt)
        ] {
            let tomorrow = MedicationTapDose.comingAfterToday(
                medication, doses: rows, settled: rows.compactMap(MedicationSettledDose.init(row:)), timeZone: zone, now: now
            )
            #expect(tomorrow?.scheduledAt == midnight)
            #expect(Self.tap(rows + [tomorrow].compactMap(\.self), now: now).recorded?.scheduledAt == meant)
            let inReach = IntakeSlotAttribution.inReach(slots, of: now, calendar: Self.berlin)
            for skipped in [false, true] {
                let form = IntakeSlotAttribution.resolve(takenAt: now, daySlots: inReach, skipped: skipped, countNear: true)
                #expect((form.scheduledFor ?? form.forceSlotInstant) == meant)
            }
        }
    }

    @Test("08:00 taken, tapped again at 08:02: noon's is asked about, one due or missed is booked as ever")
    func secondTap() {
        let last = Self.at(12, 25, 8), noon = Self.row(Self.at(12, 25, 12)), soon = Self.row(Self.at(12, 25, 9, 2))
        let done = Self.row(last, .taken), night = Self.row(Self.at(12, 25, 7))
        func tap(_ rows: [MedicationIntake], _ minute: Int, last: Date? = last) -> MedicationTapDose {
            MedicationTapDose.resolve(medicationId: "m1", rows: rows, lastTakenAt: last, now: Self.at(12, 25, 8, minute))
        }
        #expect(tap([done, noon], 2) == .ask(noon))
        #expect(tap([done, noon], 15) == .ask(noon))
        #expect(tap([done, noon], 16) == .dose(noon))
        #expect(tap([noon], 2, last: nil) == .dose(noon))
        #expect(tap([done, soon], 2) == .dose(soon), "an hour ahead is due")
        #expect(tap([done, soon], 1) == .ask(soon))
        #expect(tap([done, night, noon], 2) == .dose(night))
        for status in [IntakeStatus.taken, .skipped, .snoozed] {
            let now = Self.at(12, 25, 8, 2)
            #expect(MedicationTapDose.asks(about: noon, status, lastTakenAt: last, now: now) == (status != .snoozed))
            #expect(!MedicationTapDose.asks(about: noon, status, now: now))
            let medication = Medication(id: "m1", name: "Lisinopril", dose: "5 mg", schedule: MedicationSchedule(times: []))
            let asked = MedicationQuickInterstitial.before(status, of: noon, medication: medication, lastTakenAt: last, now: now)
            #expect((asked != nil) == (status != .snoozed))
        }
    }

    @Test("a tracked injection asks for its site before the take, on the card and on its page; tablets and a skip do not")
    func asksForTheSite() {
        func medication(_ form: String) -> Medication {
            Medication(
                id: "m1", name: "Insulin", dose: "10 IU", schedule: MedicationSchedule(times: []), deliveryForm: form,
                trackInjectionSites: true
            )
        }
        func question(_ status: IntakeStatus, _ form: String = "INJECTION", hour: Int = 20) -> String? {
            MedicationQuickInterstitial.before(
                status, of: Self.row(Self.at(12, 25, hour)), medication: medication(form), now: Self.at(12, 25, 9)
            )?.id
        }
        let near = "site:\(Self.row(Self.at(12, 25, 9)).id)"
        #expect(question(.taken, hour: 9) == near)
        #expect(question(.taken, "ORAL", hour: 9) == nil)
        #expect(question(.skipped, hour: 9) == nil)
        #expect(question(.snoozed, hour: 9) == nil)
        // Hours ahead the form comes first, as on the card.
        #expect(question(.taken) == "dose:m1")
        #expect(question(.skipped) == "skip:m1")
        #expect(question(.snoozed) == nil)
    }

    @Test("the form that asks opens on the dose that was tapped")
    func asksAboutTheTappedDose() {
        let evening = Self.row(Self.at(12, 25, 20)), now = Self.at(12, 25, 9)
        let medication = Medication(id: "m1", name: "Lisinopril", dose: "5 mg", schedule: MedicationSchedule(times: []))
        for status in [IntakeStatus.taken, .skipped] {
            guard case let .deviatingDose(target) = MedicationQuickInterstitial.before(
                status,
                of: evening,
                medication: medication,
                now: now
            ) else {
                Issue.record("hours ahead the form comes first")
                return
            }
            #expect(target.slot == evening.scheduledAt)
            #expect(target.isSkip == (status == .skipped))
        }
    }

    @Test("a dose whose window has closed still goes first: the next one is not ticked off for it")
    func closedWindow() {
        func rows(_ next: Int) -> [MedicationIntake] {
            [Self.row(Self.at(12, 25, 8)), Self.row(Self.at(12, 25, next))]
        }
        #expect(Self.tap(rows(18), now: Self.at(12, 25, 12, 30)) == .dose(rows(18)[0]))
        #expect(Self.tap(rows(14), now: Self.at(12, 25, 12, 30)) == .dose(rows(14)[0]))
        #expect(Self.tap(rows(14), now: Self.at(12, 25, 13, 5)) == .dose(rows(14)[1]))
        #expect(Self.tap(rows(20), now: Self.at(12, 25, 14, 30)) == .dose(rows(20)[0]))
    }

    @Test("the form counts an entry for 13:30 for the forgotten 08:00, not for 18:00")
    func form() {
        let slots = [8, 18].map { IntakeSlotAttribution.DaySlot(instant: Self.at(12, 25, $0), time: TimeOfDay(hour: $0, minute: 0)) }
        func slot(_ hour: Int, _ minute: Int) -> Date? {
            IntakeSlotAttribution.meantSlot(takenAt: Self.at(12, 25, hour, minute), daySlots: slots)?.instant
        }
        #expect(slot(13, 30) == Self.at(12, 25, 8))
        #expect(slot(17, 5) == Self.at(12, 25, 18))
        #expect(slot(8, 10) == Self.at(12, 25, 8))
        #expect(slot(14, 30) == Self.at(12, 25, 8))
        #expect(slot(7, 0) == Self.at(12, 25, 8))
    }

    @Test("a dose taken, skipped or missed is not meant, a snoozed one is")
    func states() {
        let slot = Self.at(12, 25, 8), now = Self.at(12, 25, 8, 20)
        for status in [IntakeStatus.taken, .skipped, .missed] {
            #expect(Self.tap([Self.row(slot, status)], now: now) == .none)
        }
        #expect(Self.tap([Self.row(slot, .snoozed)], now: now).recorded != nil)
        #expect(MedicationTapDose.resolve(medicationId: "m2", rows: [Self.row(slot)], now: now) == .none)
    }

    @Test("a weekly dose of days ago goes before the next one")
    func weekly() {
        let slot = Self.row(Self.at(12, 20, 9)), next = Self.row(Self.at(12, 23, 14))
        let now = Self.at(12, 23, 9)
        #expect(Self.tap([slot, next], now: now) == .dose(slot))
    }

    @Test("both clock changes: the distance is real time, not the clock's")
    func clockChanges() {
        // 25 October 2026, 03:00 is 02:00 again: 23:30 to 03:10 are 4 h 40 min.
        let autumn = Self.row(Self.at(10, 24, 23, 30)), autumnNight = Self.row(Self.at(10, 25, 23, 30))
        #expect(Self.tap([autumn, autumnNight], now: autumn.scheduledAt.addingTimeInterval(4 * 3600)) == .dose(autumn))
        // 28 March 2027, 02:00 is 03:00: at 04:10 only 3 h 40 min have passed.
        let spring = Self.row(Self.at(3, 27, 23, 30)), springNight = Self.row(Self.at(3, 28, 23, 30))
        #expect(Self.tap([spring, springNight], now: Self.at(3, 28, 4, 10)) == .dose(spring))
        #expect(Self.tap([springNight], now: Self.at(3, 28, 4, 10)) == .ask(springNight))
    }

    @Test("the words carry the day only when it is another one")
    func words() {
        let now = Self.at(12, 25, 0, 10)
        let late = MedicationTapDose.words(for: Self.at(12, 24, 23, 30), now: now, calendar: Self.berlin)
        let tonight = MedicationTapDose.words(for: Self.at(12, 25, 23, 30), now: now, calendar: Self.berlin)
        #expect(late != tonight)
        #expect(late.contains(HLDateFormat.dayMonth(Self.at(12, 24, 23, 30))))
        #expect(!tonight.contains(HLDateFormat.dayMonth(Self.at(12, 25, 23, 30))))
    }

    @Test("a snooze the dose cannot hold is not offered; the other answers stay")
    func snoozeOffered() {
        let ask = DailyAsk(
            kind: "medication_due", tier: "now", itemKey: "k", title: "Lisinopril", body: nil, subject: nil,
            actions: [
                .init(labelKey: "take", intent: "dose.log", href: nil),
                .init(labelKey: "later", intent: "dose.snooze:m1", href: nil)
            ],
            learnMore: nil
        )
        #expect(TodayAskRoute.offered(ask, canSnooze: { _ in true }) == ask)
        let without = TodayAskRoute.offered(ask) { $0 != "m1" }
        #expect(without.actions == [ask.actions[0]])
        #expect(without.itemKey == ask.itemKey)
    }
}
