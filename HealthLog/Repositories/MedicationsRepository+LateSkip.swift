import Foundation

// **A skip never takes a take back.**
//
// A skip can reach the server long after it was tapped. The dose may have
// been taken meanwhile, here, on another device or on the web. Written by the
// id of its row, a skip clears `takenAt` whatever is there.
//
// Since 1.49.0 the routes that name the slot refuse it themselves, under the
// slot's lock (`alreadyTaken`), so a skip of an open dose goes out that way.
// What waits in the outbox under a row's id, or for an older server, is asked
// about right before it is sent. Without an answer nothing goes out. A take
// the person changes to skipped on purpose says so (`replacesTake`).

extension MedicationsRepository {
    /// Before a queued skip is sent by its slot. A server from 1.49.0 on
    /// refuses it on a take itself.
    func requireNoTakeUnlessServerDoes(medicationId: String, slotAt: Date?) async throws {
        guard let slotAt, !MedicationCapabilities.isOpen(.bulkAlreadyTaken, defaults: capabilityDefaults) else { return }
        try await requireNoTake(medicationId: medicationId, slotAt: slotAt)
    }

    /// The same for one recorded event, wherever the server keeps it. With
    /// `after`, a take the person knew when they changed it to skipped does
    /// not stand in the way; a later one does.
    func requireNoTake(medicationId: String, eventId: String, after: Date?) async throws {
        try await requireNoTake(medicationId: medicationId, around: nil, after: after) { $0.intake?.id == eventId }
    }

    /// The same for a row of the today list. A row of another day is found by
    /// the slot this device noted for the write; one nobody can place is
    /// refused and kept, never sent on the chance.
    func requireNoTake(row id: String, writeKey: String, after: Date?) async throws {
        if let row = try await todayIntakes().first(where: { $0.id == id }) {
            guard row.status == .taken else { return }
            return try Self.refuse(takenAt: row.takenAt, source: row.takenVia, after: after)
        }
        guard let noted = ownDoseLedger.read().first(where: { $0.writeKey == writeKey }) else {
            throw HLError.writeConflictUnresolved("medications.intake.skip")
        }
        try await requireNoTake(medicationId: noted.medicationId, slotAt: noted.slotAt, after: after)
    }

    private func requireNoTake(medicationId: String, slotAt: Date, after: Date? = nil) async throws {
        try await requireNoTake(medicationId: medicationId, around: slotAt, after: after) {
            $0.kind == "slot" && abs($0.at.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
        }
    }

    private func requireNoTake(
        medicationId: String,
        around slotAt: Date?,
        after: Date?,
        where matches: (MedicationDoseHistoryRow) -> Bool
    ) async throws {
        let day: TimeInterval = 24 * 60 * 60
        let history: MedicationDoseHistoryEnvelope
        do {
            history = try await doseHistory(
                medicationID: medicationId, from: slotAt?.addingTimeInterval(-day), to: slotAt?.addingTimeInterval(day)
            )
        } catch HLError.server(status: 404, _, _) {
            // No such route (before 1.15.18) or no such medication: the skip
            // itself gets the answer.
            return
        }
        for row in history.rows where matches(row) {
            guard let takenAt = row.intake?.takenAt else { continue }
            try Self.refuse(takenAt: takenAt, source: nil, after: after)
        }
    }

    private static func refuse(takenAt: Date?, source: String?, after: Date?) throws {
        if let after, let takenAt, takenAt <= after { return }
        throw MedicationAlreadyTaken(takenAt: takenAt, source: source)
    }

    /// A refused skip leaves the take as the word on the slot, so no surface
    /// goes on showing the dose as skipped.
    func noteTakeHeld(_ already: MedicationAlreadyTaken, writeKey: String) async {
        guard let noted = ownDoseLedger.read().first(where: { $0.writeKey == writeKey }) else { return }
        ownDoseLedger.record(ResolvedDose(
            medicationId: noted.medicationId, slotAt: noted.slotAt, takenAt: already.takenAt, source: already.source, outcome: .taken
        ))
        await OwnDoseWrite.announce(OwnDoseWrite.Dose(medicationId: noted.medicationId, slots: [noted.slotAt], taken: true))
    }
}
