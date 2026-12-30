import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

// #191 — the one intake form says where a logged dose counts before it is
// saved: within ±60 min of a dose for that slot (`scheduledFor`), later the
// same day for the open dose before it, however late, up to 6 h before a dose
// for that (`forceSlotInstant`, unless switched off), else it is an extra dose.
// A skip names its slot by the same rule; no dose times, no skip.

@Suite("Intake slot attribution (#191 one intake form)")
struct IntakeSlotAttributionTests {
    static let zone = TimeZone(identifier: "Europe/Berlin")!

    static var calendar: Calendar {
        MedicationDueRule.calendar(timeZone: zone)
    }

    /// 2026-11-20 at `hour:minute` in Berlin.
    static func at(_ hour: Int, _ minute: Int, day: Int = 20) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    static func tod(_ hour: Int, _ minute: Int = 0) -> TimeOfDay {
        TimeOfDay(hour: hour, minute: minute)
    }

    static func medication(
        dose: String = "5 mg",
        entries: [ScheduleEntry],
        asNeeded: Bool = false
    ) -> Medication {
        Medication(
            id: "med-1",
            name: "Lisinopril",
            dose: dose,
            schedule: MedicationSchedule(entries: entries),
            asNeeded: asNeeded
        )
    }

    static func daily(_ times: [TimeOfDay], dose: String? = nil) -> ScheduleEntry {
        ScheduleEntry(cadence: .daily, timesOfDay: times, dose: dose, windowStart: times.first ?? tod(8))
    }

    static func resolve(
        _ takenAt: Date,
        _ times: [TimeOfDay] = [tod(8)],
        skipped: Bool = false,
        countNear: Bool = true
    ) -> IntakeSlotAttribution {
        IntakeSlotAttribution.resolve(
            takenAt: takenAt,
            times: times,
            skipped: skipped,
            countNear: countNear,
            calendar: calendar
        )
    }

    // MARK: - Exact

    @Test("a take within 60 min counts for the slot and writes scheduledFor")
    func exactTake() {
        let attribution = Self.resolve(Self.at(8, 30))
        guard case let .slot(slot) = attribution else {
            Issue.record("expected .slot, got \(attribution)")
            return
        }
        #expect(slot.time == Self.tod(8))
        #expect(slot.instant == Self.at(8, 0))
        #expect(slot.gapMinutes == 30)
        #expect(attribution.scheduledFor == Self.at(8, 0))
        #expect(attribution.forceSlotInstant == nil)
        #expect(attribution.nearSlot == nil, "no switch for an on-time take")
    }

    @Test("a take before the slot counts too (the gap is unsigned)")
    func earlyTake() {
        #expect(Self.resolve(Self.at(7, 15)).scheduledFor == Self.at(8, 0))
    }

    @Test("60 minutes off is still on time, 61 is late")
    func sixtyMinuteEdge() {
        if case .slot = Self.resolve(Self.at(9, 0)) {} else { Issue.record("09:00 must count on time") }
        if case .late = Self.resolve(Self.at(9, 1)) {} else { Issue.record("09:01 must count as late") }
        if case .slot = Self.resolve(Self.at(7, 0)) {} else { Issue.record("07:00 must count on time") }
    }

    // MARK: - Near

    @Test("a take 1 to 6 h off counts as late with the switch on (forceSlotInstant)")
    func nearSwitchOn() {
        let attribution = Self.resolve(Self.at(10, 30))
        guard case let .late(slot) = attribution else {
            Issue.record("expected .late, got \(attribution)")
            return
        }
        #expect(slot.instant == Self.at(8, 0))
        #expect(attribution.forceSlotInstant == Self.at(8, 0))
        #expect(attribution.scheduledFor == nil)
        #expect(attribution.nearSlot?.time == Self.tod(8), "the switch shows")
    }

    @Test("with the switch off the near take is an extra dose and keeps the switch in view")
    func nearSwitchOff() {
        let attribution = Self.resolve(Self.at(10, 30), countNear: false)
        guard case let .extra(nearSlot) = attribution else {
            Issue.record("expected .extra, got \(attribution)")
            return
        }
        #expect(nearSlot?.time == Self.tod(8))
        #expect(attribution.scheduledFor == nil)
        #expect(attribution.forceSlotInstant == nil)
        #expect(attribution.nearSlot != nil)
    }

    @Test("six hours ahead is still near, a minute more is an extra dose; behind it there is no such end")
    func sixHourEdge() {
        #expect(Self.resolve(Self.at(14, 1)).forceSlotInstant == Self.at(8, 0))
        #expect(Self.resolve(Self.at(23, 0)).forceSlotInstant == Self.at(8, 0))
        #expect(Self.resolve(Self.at(1, 59)) == .extra(nearSlot: nil))
        if case .late = Self.resolve(Self.at(2, 0)) {} else { Issue.record("02:00 must count as late") }
    }

    // MARK: - Extra, several slots

    @Test("of several dose times the one due wins")
    func nearestOfSeveral() {
        let times = [Self.tod(8), Self.tod(20)]
        #expect(Self.resolve(Self.at(19, 30), times).scheduledFor == Self.at(20, 0))
        #expect(Self.resolve(Self.at(8, 45), times).scheduledFor == Self.at(8, 0))
        // 13:00 is 7 h from both: the one before it is still open.
        #expect(Self.resolve(Self.at(13, 0), [Self.tod(6), Self.tod(20)]).forceSlotInstant == Self.at(6, 0))
    }

    struct Sent {
        let take: Date?
        let skip: Date?
        let extra: Bool
    }

    /// The slot a take and a skip at `takenAt` go out for, by the fields sent.
    private static func sent(_ takenAt: Date, _ slots: [Date]) -> Sent {
        sent(takenAt, daySlots: slots.map {
            let time = calendar.dateComponents([.hour, .minute], from: $0)
            return .init(instant: $0, time: tod(time.hour!, time.minute!))
        })
    }

    static func sent(_ takenAt: Date, daySlots: [IntakeSlotAttribution.DaySlot]) -> Sent {
        let day = IntakeSlotAttribution.DayRead.known(daySlots).inReach(of: takenAt, calendar: calendar)
        func write(_ skipped: Bool) -> IntakeFormWrite {
            IntakeFormWrite(
                attribution: .resolve(takenAt: takenAt, day: day, skipped: skipped, countNear: true),
                takenAt: takenAt, skipped: skipped, dose: "5 mg", configuredDose: "5 mg"
            )
        }
        let take = write(false), skip = write(true)
        #expect(skip.forceSlotInstant == nil && !skip.extraDose, "the server takes a skip's dose from scheduledFor")
        return Sent(take: take.forceSlotInstant ?? take.scheduledFor, skip: skip.scheduledFor, extra: take.extraDose)
    }

    @Test("an earlier open dose of the day goes first, taken or skipped", arguments: [
        (13, 30, 8), (14, 30, 8), (16, 30, 8), (17, 0, 18), (17, 5, 18), (18, 30, 18), (7, 30, 8)
    ])
    func earlierOpenFirst(hour: Int, minute: Int, slot: Int) {
        let sent = Self.sent(Self.at(hour, minute), [Self.at(8, 0), Self.at(18, 0)])
        #expect(sent.take == Self.at(slot, 0))
        #expect(sent.skip == Self.at(slot, 0))
        #expect(!sent.extra)
    }

    @Test("with 08:00 answered the next one is meant, up to six hours ahead")
    func nextOne() {
        let near = Self.sent(Self.at(14, 30), [Self.at(18, 0)])
        #expect(near.take == Self.at(18, 0) && near.skip == Self.at(18, 0))
        let far = Self.sent(Self.at(11, 0), [Self.at(18, 0)])
        #expect(far.take == nil && far.extra)
        #expect(far.skip == nil)
    }

    @Test("over midnight last evening's dose is meant, up to six hours")
    func eveningBefore() {
        let slots = [Self.at(23, 30), Self.at(23, 30, day: 21)]
        let sent = Self.sent(Self.at(0, 10, day: 21), slots)
        #expect(sent.take == Self.at(23, 30) && sent.skip == Self.at(23, 30))
        let late = Self.sent(Self.at(5, 31, day: 21), slots)
        #expect(late.take == nil && late.extra)
        #expect(late.skip == nil)
    }

    // MARK: - Skip

    @Test("a skip names the dose before it that day, however far")
    func skip() {
        let attribution = Self.resolve(Self.at(15, 0), skipped: true)
        guard case let .skip(slot) = attribution else {
            Issue.record("expected .skip, got \(attribution)")
            return
        }
        #expect(slot.instant == Self.at(8, 0))
        #expect(attribution.scheduledFor == Self.at(8, 0))
        #expect(attribution.forceSlotInstant == nil)
    }

    // MARK: - No dose times

    @Test("without dose times a take is an extra dose and there is nothing to skip")
    func noDoseTimes() {
        #expect(Self.resolve(Self.at(8, 0), []) == .extra(nearSlot: nil))
        #expect(Self.resolve(Self.at(8, 0), [], skipped: true) == .noSlot)
        let medication = Self.medication(entries: [])
        #expect(IntakeSlotAttribution.slotTimes(of: medication).isEmpty)
        #expect(!IntakeSlotAttribution.offersSkip(for: medication))
    }

    @Test("an as-needed medication or entry has no dose times")
    func asNeededHasNoTimes() {
        let prnEntry = ScheduleEntry(cadence: .asNeeded, timesOfDay: [], windowStart: Self.tod(8))
        #expect(IntakeSlotAttribution.slotTimes(of: [prnEntry]).isEmpty)
        let prn = Self.medication(entries: [Self.daily([Self.tod(8)])], asNeeded: true)
        #expect(!IntakeSlotAttribution.offersSkip(for: prn))
    }

    @Test("dose times are distinct and sorted; an entry without times uses its window start")
    func slotTimes() {
        let entries = [
            Self.daily([Self.tod(20), Self.tod(8)]),
            Self.daily([Self.tod(8)]),
            ScheduleEntry(cadence: .daily, timesOfDay: [], windowStart: Self.tod(13, 30))
        ]
        #expect(IntakeSlotAttribution.slotTimes(of: entries) == [Self.tod(8), Self.tod(13, 30), Self.tod(20)])
    }

    // MARK: - Day boundary

    @Test("only slots on the take's own day count: 00:15 is not yesterday's 23:30 dose")
    func dayBoundary() {
        let times = [Self.tod(23, 30)]
        let takenAt = Self.at(0, 15, day: 21)
        #expect(Self.resolve(takenAt, times) == .extra(nearSlot: nil))
        #expect(Self.resolve(takenAt, times, skipped: true) == .noSlot)
        // 23:10 the same evening counts on time.
        #expect(Self.resolve(Self.at(23, 10, day: 21), times).scheduledFor == Self.at(23, 30, day: 21))
    }

    // MARK: - Dose

    @Test("the configured dose is the counted slot's schedule dose, else the medication's")
    func configuredDose() {
        let medication = Self.medication(
            dose: "5 mg",
            entries: [Self.daily([Self.tod(8)], dose: "2.5 mg"), Self.daily([Self.tod(20)])]
        )
        let morning = Self.resolve(Self.at(8, 10), [Self.tod(8), Self.tod(20)])
        let evening = Self.resolve(Self.at(20, 10), [Self.tod(8), Self.tod(20)])
        let extra = Self.resolve(Self.at(1, 0), [Self.tod(8), Self.tod(20)])
        #expect(IntakeSlotAttribution.configuredDose(for: medication, attribution: morning) == "2.5 mg")
        #expect(IntakeSlotAttribution.configuredDose(for: medication, attribution: evening) == "5 mg")
        #expect(IntakeSlotAttribution.configuredDose(for: medication, attribution: extra) == "5 mg")
    }

    // MARK: - The request body

    private func encodedBody(_ write: IntakeFormWrite) throws -> [String: Any] {
        let body = MedicationsRepository.MedicationIdIntakeBody(
            scheduledFor: write.scheduledFor,
            takenAt: write.skipped ? nil : write.takenAt,
            skipped: write.skipped,
            idempotencyKey: "k-1",
            doseTaken: write.doseTaken,
            forceSlotInstant: write.forceSlotInstant
        )
        let data = try JSONEncoder.hlDefault.encode(body)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("an on-time take sends scheduledFor and no doseTaken for the planned dose")
    func bodyExact() throws {
        let attribution = Self.resolve(Self.at(8, 20))
        let write = IntakeFormWrite(
            attribution: attribution, takenAt: Self.at(8, 20), skipped: false,
            dose: " 5 mg ", configuredDose: "5 mg"
        )
        #expect(write.scheduledFor == Self.at(8, 0))
        #expect(write.doseTaken == nil, "the untouched planned dose is not a deviation")
        let object = try encodedBody(write)
        #expect(object["scheduledFor"] is String)
        #expect(object["takenAt"] is String)
        #expect(object["forceSlotInstant"] == nil)
        #expect(object["doseTaken"] == nil)
        #expect(object["skipped"] as? Bool == false)
        #expect(object["source"] == nil)
    }

    @Test("a late take sends forceSlotInstant and a deviating dose")
    func bodyLate() throws {
        let attribution = Self.resolve(Self.at(10, 0))
        let write = IntakeFormWrite(
            attribution: attribution, takenAt: Self.at(10, 0), skipped: false,
            dose: "2.5 mg", configuredDose: "5 mg"
        )
        #expect(write.forceSlotInstant == Self.at(8, 0))
        #expect(write.doseTaken == "2.5 mg")
        let object = try encodedBody(write)
        #expect(object["forceSlotInstant"] is String)
        #expect(object["scheduledFor"] == nil)
        #expect(object["doseTaken"] as? String == "2.5 mg")
    }

    @Test("an extra dose sends no slot field")
    func bodyExtra() throws {
        let attribution = Self.resolve(Self.at(10, 0), countNear: false)
        let write = IntakeFormWrite(
            attribution: attribution, takenAt: Self.at(10, 0), skipped: false,
            dose: "", configuredDose: "5 mg"
        )
        #expect(write.doseTaken == nil, "an emptied field records the planned dose")
        let object = try encodedBody(write)
        #expect(object["scheduledFor"] == nil)
        #expect(object["forceSlotInstant"] == nil)
    }

    @Test("a skip sends the skipped slot and never a dose")
    func bodySkip() throws {
        let attribution = Self.resolve(Self.at(9, 30), skipped: true)
        let write = IntakeFormWrite(
            attribution: attribution, takenAt: Self.at(9, 30), skipped: true,
            dose: "2.5 mg", configuredDose: "5 mg"
        )
        #expect(write.doseTaken == nil)
        let object = try encodedBody(write)
        #expect(object["skipped"] as? Bool == true)
        #expect(object["scheduledFor"] is String)
        #expect(object["takenAt"] == nil)
        #expect(object["doseTaken"] == nil)
    }

    // MARK: - Words

    @MainActor
    @Test("the line under the fields says something of its own for every case")
    func lines() {
        let slot = IntakeSlotAttribution.Slot(time: Self.tod(8), instant: Self.at(8, 0), gapMinutes: 0)
        let cases: [IntakeSlotAttribution] = [
            .slot(slot), .late(slot), .skip(slot), .extra(nearSlot: slot), .extra(nearSlot: nil), .noSlot, .unresolved
        ]
        let lines = cases.map { MedicationIntakeForm.line(for: $0, takenAt: Self.at(10, 0), calendar: Self.calendar) }
            + [MedicationIntakeForm.line(for: .late(slot), takenAt: Self.at(4, 30), calendar: Self.calendar)]
        #expect(lines.allSatisfy { !$0.isEmpty && !$0.contains("med.intake_form") })
        #expect(Set(lines).count == lines.count, "taken before its time is not late")
    }

    // MARK: - "Not read" is not "none"

    /// A take offline went out as `extraDose: true`: the 08:00 dose it was for
    /// stayed open, reminded again, and invited a second tablet.
    @Test("while the day cannot be read a take names no dose and claims no extra one")
    func unknownDay() {
        let attribution = IntakeSlotAttribution.resolve(takenAt: Self.at(8, 5), day: .unknown, skipped: false, countNear: true)
        #expect(attribution == .unresolved)
        let write = IntakeFormWrite(attribution: attribution, takenAt: Self.at(8, 5), skipped: false, dose: "5 mg", configuredDose: "5 mg")
        #expect(!write.extraDose && write.scheduledFor == nil && write.forceSlotInstant == nil)
        let fields = DoseTakeRule.singleRouteFields(
            scheduledFor: write.scheduledFor, forceSlotInstant: write.forceSlotInstant,
            takenAt: write.takenAt, skipped: write.skipped, extraDose: write.extraDose
        )
        #expect(!fields.extraDose && fields.scheduledFor == nil && fields.forceSlotInstant == nil)
    }

    @Test("a day known to have no dose still makes an extra dose, an open one counts")
    func knownDay() {
        #expect(IntakeSlotAttribution
            .resolve(takenAt: Self.at(8, 5), day: .known([]), skipped: false, countNear: true) == .extra(nearSlot: nil))
        let eight = IntakeSlotAttribution.DaySlot(instant: Self.at(8, 0), time: Self.tod(8))
        let counted = IntakeSlotAttribution.resolve(takenAt: Self.at(8, 5), day: .known([eight]), skipped: false, countNear: true)
        #expect(counted.scheduledFor == Self.at(8, 0))
    }

    @Test("nothing is saved while the day loads, and a skip only with a dose to skip")
    func savingWaits() {
        let eight = IntakeSlotAttribution.DaySlot(instant: Self.at(8, 0), time: Self.tod(8))
        func canSave(_ read: IntakeSlotAttribution.DayRead, _ skipped: Bool) -> Bool {
            IntakeFormSkipTests.form(at: Self.at(8, 5), read).canSave(skipped: skipped)
        }
        for skipped in [false, true] {
            #expect(!canSave(.loading, skipped))
            #expect(canSave(.unknown, skipped) == !skipped)
            #expect(canSave(.known([]), skipped) == !skipped)
            #expect(canSave(.known([eight]), skipped))
        }
    }

    // MARK: - Update path: a medication from an older cache

    /// A cache blob from before `entries` existed, with no times: the
    /// medication decodes with no dose times, so the form offers Taken only.
    @Test("an older cached medication without dose times only offers Taken")
    func olderCacheWithoutDoseTimes() throws {
        let schedule = try JSONDecoder().decode(MedicationSchedule.self, from: Data(#"{"times":[]}"#.utf8))
        let medication = Medication(id: "med-old", name: "Old", dose: "1 tab", schedule: schedule)
        #expect(!IntakeSlotAttribution.offersSkip(for: medication))
        // A take is recorded as an extra dose, without a slot field.
        let attribution = IntakeSlotAttribution.resolve(
            takenAt: Self.at(8, 0),
            times: IntakeSlotAttribution.slotTimes(of: medication),
            skipped: false,
            countNear: true,
            calendar: Self.calendar
        )
        #expect(attribution == .extra(nearSlot: nil))
        #expect(attribution.scheduledFor == nil && attribution.forceSlotInstant == nil)
    }

    /// The same older blob with times re-derives a legacy entry, so its dose
    /// time still counts and Skip is offered.
    @Test("an older cached medication with times still offers Skip")
    func olderCacheWithTimes() throws {
        let schedule = try JSONDecoder().decode(
            MedicationSchedule.self,
            from: Data(#"{"times":[{"hour":8,"minute":0}]}"#.utf8)
        )
        let medication = Medication(id: "med-old", name: "Old", dose: "1 tab", schedule: schedule)
        #expect(IntakeSlotAttribution.offersSkip(for: medication))
        #expect(IntakeSlotAttribution.slotTimes(of: medication) == [Self.tod(8)])
    }
}

@Suite("Skipped stays Skipped in the intake form")
struct IntakeFormSkipTests {
    private typealias Base = IntakeSlotAttributionTests

    static func form(
        at takenAt: Date, _ read: IntakeSlotAttribution.DayRead, medicationID: String = "m1", named: IntakeFormDay.Named? = nil
    ) -> IntakeFormDay {
        IntakeFormDay(medicationID: medicationID, takenAt: takenAt, read: read, calendar: Base.calendar, named: named)
    }

    @Test("opened freely, a skip reaches six hours ahead and no further, and an open one of the past always")
    func freeSkip() {
        func slot(_ hour: Int, _ minute: Int) -> IntakeSlotAttribution.DaySlot {
            .init(instant: Base.at(hour, minute), time: Base.tod(hour, minute))
        }
        let evening = slot(21, 15)
        for (hour, minute, reaches) in [(10, 20, false), (15, 14, false), (15, 15, true), (20, 50, true), (23, 50, true)] {
            let form = Self.form(at: Base.at(hour, minute), .known([evening]))
            #expect(form.attribution(skipped: true, countNear: true).scheduledFor == (reaches ? evening.instant : nil))
            #expect(form.canSave(skipped: true) == reaches)
            #expect(form.canSave(skipped: false))
        }
        let late = Self.form(at: Base.at(20, 0), .known([slot(7, 0), slot(23, 30)]))
        #expect(late.attribution(skipped: true, countNear: true).scheduledFor == Base.at(7, 0))
    }

    @Test("opened from a dose, that one is skipped however far ahead, offline too")
    func skipFromACard() {
        let now = Base.at(10, 20), evening = Base.at(21, 15), nextWeek = evening.addingTimeInterval(7 * 86400)
        let open = IntakeSlotAttribution.DaySlot(instant: evening, time: Base.tod(21, 15))
        for (slot, read) in [
            (evening, IntakeSlotAttribution.DayRead.known([open])), (evening, .unknown), (nextWeek, .known([open])), (nextWeek, .known([]))
        ] {
            let form = Self.form(at: now, read, named: .init(medicationID: "m1", instant: slot, openedAt: now))
            let skip = form.attribution(skipped: true, countNear: true)
            #expect(form.offersSkip)
            #expect(form.canSave(skipped: true))
            #expect(skip.scheduledFor == slot)
            #expect(MedicationIntakeForm.line(for: skip, takenAt: now, calendar: Base.calendar).contains(HLTimeFormat
                    .clock(minutesAfterMidnight: 21 * 60 + 15)))
            // A take of it stays an extra dose, said as before.
            #expect(form.attribution(skipped: false, countNear: true).scheduledFor == nil)
        }
        // Nearer doses do not push it aside.
        let noon = IntakeSlotAttribution.DaySlot(instant: Base.at(12, 0), time: Base.tod(12))
        let both = Self.form(at: now, .known([noon, open]), named: .init(medicationID: "m1", instant: evening, openedAt: now))
        #expect(both.attribution(skipped: true, countNear: true).scheduledFor == evening)
    }

    @Test("another day or another medication lets go of the dose; nothing to skip is said, never turned into a take")
    func namedDoseEnds() {
        let now = Base.at(10, 20), evening = Base.at(21, 15), yesterday = now.addingTimeInterval(-86400)
        let named = IntakeFormDay.Named(medicationID: "m1", instant: evening, openedAt: now)
        let elsewhere = [
            Self.form(at: yesterday, .known([]), named: named), Self.form(at: now, .known([]), medicationID: "m2", named: named),
            // Settled on another device while the form was open.
            Self.form(at: now, .known([]), named: named)
        ]
        for form in elsewhere {
            let skip = form.attribution(skipped: true, countNear: true)
            #expect(skip == .noSlot)
            #expect(!form.canSave(skipped: true))
            #expect(MedicationIntakeForm.line(for: skip, takenAt: form.takenAt, calendar: Base.calendar, isDayKnown: true)
                != MedicationIntakeForm.line(for: skip, takenAt: form.takenAt, calendar: Base.calendar))
        }
        // The other day has a dose of its own.
        let eight = IntakeSlotAttribution.DaySlot(instant: Base.at(8, 0).addingTimeInterval(-86400), time: Base.tod(8))
        let other = Self.form(at: yesterday, .known([eight]), named: named)
        #expect(other.attribution(skipped: true, countNear: true).scheduledFor == eight.instant)
        let otherMedication = Self.form(at: now, .unknown, medicationID: "m2", named: named)
        #expect(!otherMedication.canSave(skipped: true) && !otherMedication.offersSkip)
        // Back on the day it was opened, the dose is meant again.
        #expect(Self.form(at: Base.at(11, 0), .unknown, named: named).attribution(skipped: true, countNear: true).scheduledFor == evening)
    }

    @Test("the form itself never changes the choice of the person")
    func choiceStands() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("HealthLog/Screens/Medications/MedicationIntakeForm.swift"), encoding: .utf8
        )
        #expect(!source.contains("outcome = .taken }"))
        #expect(source.components(separatedBy: "outcome = ").count == 2, "only the seed")
    }
}
