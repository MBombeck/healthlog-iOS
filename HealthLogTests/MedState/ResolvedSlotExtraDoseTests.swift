import Foundation
@testable import HealthLog
import Testing

/// The reminder and the alarm of a dose: silent once it is taken, early too,
/// and left alone by an extra dose.
@Suite("Reminder of 20:00: a take at 19:20 silences it, an extra dose does not")
struct ResolvedSlotExtraDoseTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    private static let evening = Date(timeIntervalSince1970: 1_798_225_200) // 25 Dec 2026, 20:00 in Berlin

    private static func rings(after row: MedicationIntake) -> Bool {
        let slots = MedicationReminderCompletion.resolvedSlots(in: [row])
        let silenced = MedicationReminderCompletion.eventsToComplete(
            events: [.init(index: 0, medicationId: "m1", start: evening)], slots: slots,
            deviceTimeZone: berlin, accountTimeZone: berlin
        )
        let alarmOff = MedicationReminderCompletion.occurrenceIsResolved(
            medicationId: "m1", start: evening, slots: slots, deviceTimeZone: berlin, accountTimeZone: berlin
        )
        #expect(silenced.isEmpty == !alarmOff)
        return silenced.isEmpty
    }

    @Test("taken at 19:20 or skipped: neither reminder nor alarm")
    func early() {
        let taken = MedicationIntake(
            id: "a", medicationId: "m1", scheduledAt: Self.evening, takenAt: Self.evening.addingTimeInterval(-2400), status: .taken
        )
        #expect(!Self.rings(after: taken))
        #expect(!Self.rings(after: MedicationIntake(id: "b", medicationId: "m1", scheduledAt: Self.evening, status: .skipped)))
    }

    @Test("an extra dose at 19:57 leaves both; one the server bound to the slot does not")
    func extra() {
        let moment = Self.evening.addingTimeInterval(-180)
        #expect(Self.rings(after: MedicationIntake(id: "a", medicationId: "m1", scheduledAt: moment, takenAt: moment, status: .taken)))
        #expect(!Self.rings(after: MedicationIntake(
            id: "b", medicationId: "m1", scheduledAt: moment, takenAt: moment, status: .taken,
            doseState: ServerDoseState(state: "taken", slotInstant: Self.evening)
        )))
    }

    @Test("an extra dose keeps its mark over a restart")
    func stored() throws {
        let slot = MedicationReminderCompletion.ResolvedSlot(medicationId: "m1", scheduledAt: Self.evening, isExtra: true)
        let read = try JSONDecoder().decode(MedicationReminderCompletion.ResolvedSlot.self, from: JSONEncoder().encode(slot))
        #expect(read.reach == 60)
        let old = try JSONDecoder().decode(
            MedicationReminderCompletion.ResolvedSlot.self, from: Data(#"{"medicationId":"m1","scheduledAt":0}"#.utf8)
        )
        #expect(old.reach == MedicationReminderCompletion.driftTolerance)
    }
}
