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
        try await requireNoTake(medicationId: medicationId, around: slotAt, after: after) {
            $0.kind == "slot" && abs($0.at.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
        }
    }

    /// The same for one recorded event, wherever the server keeps it.
    func requireNoTake(medicationId: String, eventId: String, after: Date? = nil) async throws {
        try await requireNoTake(medicationId: medicationId, around: nil, after: after) { $0.intake?.id == eventId }
    }

    /// The same for a row of the today list. A row of another day is found by
    /// the slot this device noted for the write; one nobody can place is
    /// refused, never sent on the chance.
    func requireNoTake(row id: String, writeKey: String, after: Date? = nil) async throws {
        if let row = try await readTodayIntakes().first(where: { $0.id == id }) {
            guard row.status == .taken else { return }
            return try Self.refuse(takenAt: row.takenAt, source: row.takenVia, after: after)
        }
        guard let noted = ownDoseLedger.read().first(where: { $0.writeKey == writeKey }) else {
            throw HLError.writeConflictUnresolved("medications.intake.skip")
        }
        try await requireNoTake(medicationId: noted.medicationId, slotAt: noted.slotAt, after: after)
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
