import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **A dose shortly past midnight is mostly the evening's.** The form read only
/// the slots of the day chosen: at 00:10 the open 23:30 dose was not among them,
/// and the take went out as an extra one while the dose stayed open.
@Suite("Doses entered over midnight")
@MainActor
struct DoseOverMidnightTests {
    private nonisolated static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        return calendar
    }()

    private nonisolated static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func slot(_ day: Int, _ hour: Int, _ minute: Int = 0) -> IntakeSlotAttribution.DaySlot {
        .init(instant: at(day, hour, minute), time: TimeOfDay(hour: hour, minute: minute))
    }

    private static func write(at takenAt: Date, _ slots: [IntakeSlotAttribution.DaySlot]) -> IntakeFormWrite {
        let day = IntakeSlotAttribution.DayRead.known(slots).inReach(of: takenAt, calendar: calendar)
        return IntakeFormWrite(
            attribution: .resolve(takenAt: takenAt, day: day, skipped: false, countNear: true),
            takenAt: takenAt, skipped: false, dose: "5 mg", configuredDose: "5 mg"
        )
    }

    /// Lists the slots that lie in the window asked for, like the server.
    private final class HistoryAPI: APIClientProtocol, Sendable {
        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let query = Dictionary(request.query, uniquingKeysWith: { $1 })
            let from = query["from"].flatMap(WireDate.instant) ?? .distantFuture
            let to = query["to"].flatMap(WireDate.instant) ?? .distantPast
            let format = ISO8601DateFormatter()
            let rows = [23, 24, 25].map { DoseOverMidnightTests.at($0, 23, 30) }.filter { (from ... max(from, to)).contains($0) }.map {
                #"{"kind":"slot","at":"\#(format.string(from: $0))","timeOfDay":"23:30","status":"upcoming"}"#
            }
            let body = #"{"from":"2026-12-23T05:00:00Z","to":"2026-12-24T04:59:59Z","rows":[\#(rows.joined(separator: ","))]}"#
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(body.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    @Test("the read for the day takes in the evening before")
    func readsTheEveningBefore() async throws {
        let store = try MedicationsStore(repo: MedicationsRepository(api: HistoryAPI(), outbox: OutboxQueue(inMemory: true)))
        store.profileTimeZoneProvider = { Self.calendar.timeZone }
        let slots = try #require(await store.daySlots(medicationId: "m", day: Self.at(25, 0, 10), offersEarlier: false))
        #expect(slots.map(\.instant) == [Self.at(24, 23, 30), Self.at(25, 23, 30)])
        let sent = Self.write(at: Self.at(25, 0, 10), slots)
        #expect(sent.scheduledFor == Self.at(24, 23, 30))
        #expect(!sent.extraDose)
    }

    @Test("past its time last evening's stands behind this morning's, and counts where there is no other")
    func pastItsTime() {
        var evening = Self.slot(24, 23)
        evening.yieldsFrom = Self.at(25, 3)
        #expect(Self.write(at: Self.at(25, 2, 59), [evening, Self.slot(25, 7)]).forceSlotInstant == Self.at(24, 23))
        #expect(Self.write(at: Self.at(25, 4, 30), [evening, Self.slot(25, 7)]).forceSlotInstant == Self.at(25, 7))
        #expect(Self.write(at: Self.at(25, 4, 30), [evening, Self.slot(25, 23)]).forceSlotInstant == Self.at(24, 23))
    }

    /// 07:00 and 23:00, with the grace the person set for the reminder.
    private static func twice(graceHours: Int?) -> Medication {
        let entries = [7, 23].map { hour in
            ScheduleEntry(
                cadence: .daily, timesOfDay: [TimeOfDay(hour: hour, minute: 0)],
                reminderGraceMinutes: graceHours.map { $0 * 60 }, windowStart: TimeOfDay(hour: hour, minute: 0)
            )
        }
        return Medication(id: "m", name: "Lisinopril", dose: "5 mg", schedule: MedicationSchedule(entries: entries))
    }

    @Test("a long grace set for the reminder does not make five in the morning mean last evening's", arguments: [nil, 8])
    func longGrace(graceHours: Int?) {
        let medication = Self.twice(graceHours: graceHours), zone = Self.calendar.timeZone
        let slots = MedicationsStore.yieldingAfterTheirTime(
            [Self.slot(24, 23), Self.slot(25, 7), Self.slot(25, 23)], before: Self.at(25, 0), of: medication, timeZone: zone
        )
        #expect(slots.first?.yieldsFrom == Self.at(25, 3))
        for (hour, meant) in [(1, Self.at(24, 23)), (5, Self.at(25, 7))] {
            let now = Self.at(25, hour)
            #expect(Self.write(at: now, slots).forceSlotInstant ?? Self.write(at: now, slots).scheduledFor == meant)
            #expect(ActiveMedicationsSection.resolveAdHocScheduledFor(
                medication: medication, now: now, timeZone: zone, daySlots: slots
            ) == meant, "the card without a row")
        }
    }

    private static func plan(_ entries: [(cadence: Cadence, time: TimeOfDay)]) -> Medication {
        Medication(id: "m", name: "Lisinopril", dose: "5 mg", schedule: MedicationSchedule(entries: entries.map {
            ScheduleEntry(cadence: $0.cadence, timesOfDay: [$0.time], windowStart: $0.time)
        }))
    }

    private static func row(_ at: Date, _ time: String, _ state: String) -> MedicationDoseHistoryRow {
        MedicationDoseHistoryRow(kind: "slot", at: at, timeOfDay: time, statusRaw: "missed", stateRaw: state)
    }

    /// The history as the server lists it when the form is opened hours later.
    private static func readLater(_ rows: [MedicationDoseHistoryRow], of medication: Medication) -> [IntakeSlotAttribution.DaySlot] {
        MedicationsStore.yieldingAfterTheirTime(
            IntakeSlotAttribution.openDaySlots(rows), before: at(25, 0), of: medication, timeZone: calendar.timeZone
        )
    }

    /// The server's state is about the moment of the read. What counts is
    /// whether the dose could be taken at the time that is entered.
    @Test("entered at noon for ten past midnight it is last evening's, though missed by now; for five it is the morning's")
    func enteredLater() {
        let daily = Self.plan([(.daily, TimeOfDay(hour: 8, minute: 0)), (.daily, TimeOfDay(hour: 23, minute: 30))])
        let slots = Self.readLater([
            Self.row(Self.at(24, 23, 30), "23:30", "missed"), Self.row(Self.at(25, 8), "08:00", "missed"), Self.row(
                Self.at(25, 23, 30),
                "23:30",
                "upcoming"
            )
        ], of: daily)
        #expect(Self.write(at: Self.at(25, 0, 10), slots).scheduledFor == Self.at(24, 23, 30))
        #expect(Self.write(at: Self.at(25, 3, 30), slots).forceSlotInstant == Self.at(24, 23, 30))
        #expect(Self.write(at: Self.at(25, 5), slots).forceSlotInstant == Self.at(25, 8))
        #expect(
            IntakeSlotAttribution.meantSlot(takenAt: Self.at(25, 0, 10), daySlots: slots)?.instant == Self.at(24, 23, 30),
            "a skip as well"
        )
    }

    @Test("a weekly dose of last evening is still meant at five, for a week has days to take it")
    func weeklyEnteredLater() {
        // The 24th is a Thursday.
        let weekly = Self.plan([(.weekdays([.thu]), TimeOfDay(hour: 23, minute: 30))])
        for state in ["overdue", "missed"] {
            let slots = Self.readLater([Self.row(Self.at(24, 23, 30), "23:30", state)], of: weekly)
            #expect(Self.write(at: Self.at(25, 0, 10), slots).scheduledFor == Self.at(24, 23, 30))
            #expect(Self.write(at: Self.at(25, 5), slots).forceSlotInstant == Self.at(24, 23, 30))
            #expect(slots.first?.yieldsFrom.map { $0 > Self.at(28, 0) } == true)
        }
    }

    @Test("the server's word on when a dose is missed counts for the choice")
    func serverSaysWhen() {
        let medication = Self.twice(graceHours: 8), zone = Self.calendar.timeZone, slot = Self.at(24, 23)
        let end = { (slot: Date, state: ServerDoseState?) in
            MedicationLiveActivityPlan.missedAfter(
                MedicationIntake(id: "r", medicationId: "m", scheduledAt: slot, status: .pending, doseState: state),
                medication: medication, now: slot, timeZone: zone
            )
        }
        #expect(end(slot, nil) == Self.at(25, 3))
        #expect(end(slot, ServerDoseState(state: "overdue", slotInstant: slot, missedAfter: Self.at(25, 2))) == Self.at(25, 2))
        #expect(end(Self.at(24, 20), nil) == Self.at(25, 0), "off the plan")
    }

    @Test("a dose on another day is named with its day, one of the day chosen by its time alone")
    func namesTheDay() {
        let evening = IntakeSlotAttribution.Slot(time: TimeOfDay(hour: 23, minute: 30), instant: Self.at(24, 23, 30), gapMinutes: 0)
        let forms: [IntakeSlotAttribution] = [.slot(evening), .late(evening), .skip(evening), .extra(nearSlot: evening)]
        let texts = { (takenAt: Date) in
            forms.map { MedicationIntakeForm.line(for: $0, takenAt: takenAt, calendar: Self.calendar) }
                + [MedicationIntakeForm.countNearTitle(evening, takenAt: takenAt, calendar: Self.calendar)]
        }
        let day = HLDateFormat.dayMonth(evening.instant, relativeTo: evening.instant, calendar: Self.calendar)
        for other in [Self.at(25, 5, 29), Self.at(23, 23, 50)] {
            #expect(texts(other).allSatisfy { $0.contains(day) && !$0.contains("med.intake_form") }, "\(texts(other))")
        }
        #expect(texts(Self.at(24, 22)).allSatisfy { !$0.contains(day) })
    }

    @Test("the window reaches six hours over both ends of the day")
    func window() throws {
        let window = try #require(IntakeSlotAttribution.window(for: Self.at(25, 0, 10), calendar: Self.calendar))
        #expect(window.contains(Self.at(24, 23, 30)))
        #expect(window.lowerBound == Self.at(24, 18))
        #expect(!window.contains(Self.at(26, 6)))
    }

    @Test("past the hour it counts for the evening's dose as late, past six hours it is an extra one")
    func lateAndFar() {
        let slots = [Self.slot(24, 23, 30), Self.slot(25, 23, 30)]
        #expect(Self.write(at: Self.at(25, 2), slots).forceSlotInstant == Self.at(24, 23, 30))
        #expect(Self.write(at: Self.at(25, 5, 29), slots).forceSlotInstant == Self.at(24, 23, 30))
        #expect(Self.write(at: Self.at(25, 5, 31), slots).extraDose)
    }

    @Test("shortly before midnight the dose of 00:10 is the near one")
    func beforeMidnight() {
        #expect(Self.write(at: Self.at(24, 23, 50), [Self.slot(24, 8), Self.slot(25, 0, 10)]).scheduledFor == Self.at(25, 0, 10))
    }

    @Test("a day without a dose offers none of the evening before to skip")
    func offDay() {
        let day = IntakeSlotAttribution.DayRead.known([Self.slot(24, 21)])
        #expect(day.inReach(of: Self.at(25, 12), calendar: Self.calendar) == .known([]))
        #expect(IntakeSlotAttribution.DayRead.unknown.inReach(of: Self.at(25, 12), calendar: Self.calendar) == .unknown)
    }
}
