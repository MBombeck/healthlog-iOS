import Foundation

// **#366 — a skip never takes a take back.**
//
// A skip can reach the server long after it was tapped: from the outbox, from
// a reminder that stood on the Lock Screen for hours, from the wrist. The
// dose may have been taken meanwhile, here or on the web. Written by the id
// of its row, a skip clears `takenAt` whatever is there.
//
// Since 1.49.0 the routes that name the slot refuse it themselves, under the
// slot's lock (`alreadyTaken`), so a skip of an open dose goes out that way.
// Everywhere else (an older server, a row without a slot of its own, an edit
// in the history) the server is asked right before the write, and again
// before every send from the outbox. Without an answer nothing goes out. A
// take the person changes to skipped on purpose says so (`replacesTake`).

extension MedicationsRepository {
    /// The bulk and the single route answer `alreadyTaken` to a skip on a
    /// taken slot (server 1.49.0).
    var serverKeepsTakesOverSkips: Bool {
        MedicationCapabilities.isOpen(.bulkAlreadyTaken, defaults: capabilityDefaults)
    }

    /// A take this device knows of on the slot of a skip, whoever noted it.
    func requireNoKnownTake(medicationId: String, slotAt: Date) throws {
        let take = ownDoseLedger.read().last {
            $0.wasTaken && $0.isSameSlot(medicationId: medicationId, slotAt: slotAt)
                // The server's own record gives way to a skip, and it decides.
                && !(serverKeepsTakesOverSkips && MedicationTakenVia(wire: $0.source) == .auto)
        }
        guard let take else { return }
        throw MedicationAlreadyTaken(takenAt: take.takenAt, source: take.source)
    }

    /// Throws ``MedicationAlreadyTaken`` when the server has a take on the
    /// slot, and whatever the read threw when it could not say.
    func requireNoTake(medicationId: String, slotAt: Date, after: Date? = nil) async throws {
        try await requireNoTake(
            medicationId: medicationId, from: slotAt.addingTimeInterval(-Self.day), to: slotAt.addingTimeInterval(Self.day), after: after
        ) { Self.isSlot($0, at: slotAt) }
    }

    /// The same for one recorded event, wherever the server keeps it.
    func requireNoTake(medicationId: String, eventId: String, after: Date? = nil) async throws {
        try await requireNoTake(medicationId: medicationId, from: nil, to: nil, after: after) { $0.intake?.id == eventId }
    }

    private static func isSlot(_ row: MedicationDoseHistoryRow, at slotAt: Date) -> Bool {
        row.kind == "slot" && abs(row.at.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
    }

    /// The same for a skip that names the row of the today list. A row of
    /// another day is found by the slot this device noted for the write or
    /// queued with it, and without either in the dose history (#385); one
    /// nobody can place is refused, never sent on the chance.
    func requireNoTake(of skip: IntakeUpdate, writeKey: String, after: Date? = nil) async throws {
        if let row = try await readTodayIntakes().first(where: { $0.id == skip.intakeId }) {
            guard row.status == .taken else { return }
            return try Self.refuse(takenAt: row.takenAt, source: row.takenVia, after: after)
        }
        let noted = ownDoseLedger.read().first { $0.writeKey == writeKey }
            .map { IntakeUpdate.RowDose(medicationId: $0.medicationId, slotAt: $0.slotAt) }
        if let dose = noted ?? skip.dose {
            // The row is what gets written. Taken since and moved to another
            // time, the take stands where the row is now, not on this slot.
            return try await requireNoTake(
                medicationId: dose.medicationId, from: nil, to: max(.now, dose.slotAt.addingTimeInterval(Self.day)), after: after
            ) { $0.intake?.id == skip.intakeId || Self.isSlot($0, at: dose.slotAt) }
        }
        guard let recorded = try await recordedIntake(skip.intakeId, tappedAt: skip.takenAt) else {
            throw HLError.writeConflictUnresolved("medications.intake.skip")
        }
        if let takenAt = recorded.takenAt { try Self.refuse(takenAt: takenAt, source: nil, after: after) }
    }

    /// **#385** — the row as the dose history has it, for a skip an older
    /// build queued with nothing but the row's id. The history is kept per
    /// medication, so each is asked until one has it.
    private func recordedIntake(_ id: String, tappedAt: Date) async throws -> MedicationDoseHistoryRow.Intake? {
        for medication in try await list() {
            do {
                // A row stands for a dose of the day it was tapped on, or before.
                let history = try await doseHistory(medicationID: medication.id, to: tappedAt.addingTimeInterval(2 * Self.day))
                if let intake = history.rows.compactMap(\.intake).first(where: { $0.id == id }) { return intake }
            } catch HLError.server(status: 404, _, _) {
                continue
            }
        }
        return nil
    }

    private static let day: TimeInterval = 24 * 60 * 60

    private func requireNoTake(
        medicationId: String,
        from: Date?,
        to: Date?,
        after: Date?,
        where matches: (MedicationDoseHistoryRow) -> Bool
    ) async throws {
        let history: MedicationDoseHistoryEnvelope
        do {
            history = try await doseHistory(medicationID: medicationId, from: from, to: to)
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

    /// With `after`, a take the person knew when they changed it to skipped
    /// does not stand in the way; a later one does.
    private static func refuse(takenAt: Date?, source: String?, after: Date?) throws {
        if let after, let takenAt, takenAt <= after { return }
        throw MedicationAlreadyTaken(takenAt: takenAt, source: source)
    }

    /// A refused skip leaves the take as the word on the slot, so no surface
    /// goes on showing the dose as skipped or open.
    func noteTakeHeld(_ already: MedicationAlreadyTaken, medicationId: String, slotAt: Date) async {
        ownDoseLedger.record(ResolvedDose(
            medicationId: medicationId, slotAt: slotAt, takenAt: already.takenAt, source: already.source, outcome: .taken
        ))
        await OwnDoseWrite.announce(OwnDoseWrite.Dose(medicationId: medicationId, slots: [slotAt], taken: true))
    }

    /// The same for a queued write, by the entry it was noted under.
    func noteTakeHeld(_ already: MedicationAlreadyTaken, writeKey: String) async {
        guard let noted = ownDoseLedger.read().first(where: { $0.writeKey == writeKey }) else { return }
        await noteTakeHeld(already, medicationId: noted.medicationId, slotAt: noted.slotAt)
    }
}
