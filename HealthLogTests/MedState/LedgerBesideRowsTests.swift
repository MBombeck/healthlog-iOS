import Foundation
@testable import HealthLog
import Testing

/// **A dose the ledger knows as taken stays taken beside any row that does not
/// say so itself.** Any row near the slot hid the ledger's entry: an open one
/// read before the take, and an extra dose minutes beside it. The reminders and
/// alarms then counted the dose as open.
@Suite("Doses only the ledger knows")
struct LedgerBesideRowsTests {
    private static let slot = Date(timeIntervalSince1970: 1_798_095_600)
    private static let taken = ResolvedDose(medicationId: "m1", slotAt: slot, takenAt: slot, outcome: .taken)

    private static func row(
        _ status: IntakeStatus,
        offset: TimeInterval = 0,
        isExtra: Bool = false,
        medication: String = "m1"
    ) -> MedicationIntake {
        let at = slot.addingTimeInterval(offset)
        let takenAt = status == .taken ? (isExtra ? at : at.addingTimeInterval(90)) : nil
        return MedicationIntake(id: "r", medicationId: medication, scheduledAt: at, takenAt: takenAt, status: status)
    }

    private static func stays(beside row: MedicationIntake) -> Bool {
        !MedicationsStore.notSettled(in: [row], [taken]).isEmpty
    }

    @Test("an open, missed or unreadable row of the slot does not hide it", arguments: [IntakeStatus.pending, .snoozed, .missed, .unknown])
    func openRow(status: IntakeStatus) {
        #expect(Self.stays(beside: Self.row(status)))
    }

    @Test("an extra dose minutes beside it does not hide it, the same take does")
    func extraDose() {
        #expect(Self.stays(beside: Self.row(.taken, offset: -180, isExtra: true)))
        #expect(!Self.stays(beside: Self.row(.taken, offset: 20, isExtra: true)))
    }

    @Test("a taken or skipped row of the slot stands for it, one of another medication does not")
    func settledRow() {
        #expect(!Self.stays(beside: Self.row(.taken, offset: 120)))
        #expect(!Self.stays(beside: Self.row(.skipped, offset: 120)))
        #expect(Self.stays(beside: Self.row(.taken, medication: "m2")))
    }
}
