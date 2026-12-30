import Foundation

// **A take changed to skipped on purpose names the take it changes.**
//
// Since 1.51.0 a skip leaves a take somebody recorded alone (`alreadyTaken`):
// whoever sends it may not know that take, a card that had not caught up or a
// queue that waited for days. A person who sees the take and changes it does
// know it, and says so with its version. Changed since, the take stands.

extension MedicationsRepository {
    /// Whether `skip` says which take it replaces, on a server that checks it.
    func namesSeenTake(_ skip: IntakeUpdate) -> Bool {
        skip.seen != nil && skip.dose != nil && serverKeepsStatusKeys
    }

    /// The version a deliberate skip has to name. The list may not have said
    /// it, or the take was still waiting in the outbox when it was changed:
    /// then the row is read, and has to hold the very take the person saw.
    /// `nil` when there is nothing to name; the write gets the answer.
    private func versionToReplace(_ seen: SeenIntake, medicationId: String, eventId: String) async throws -> Int? {
        if let syncVersion = seen.syncVersion { return syncVersion }
        guard let event = try await intakeEvent(id: eventId, medicationId: medicationId) else { return nil }
        if event.takenAt != nil, !event.skipped, !seen.matches(event) { throw MedicationAlreadyTaken(takenAt: event.takenAt, source: nil) }
        return event.syncVersion
    }

    /// `POST /api/medications/intake`.
    func postStatus(_ update: IntakeUpdate, idempotencyKey: IdempotencyKey) async throws -> MedicationIntake {
        guard namesSeenTake(update), let seen = update.seen, let dose = update.dose else {
            return try await postIntake(update.wire(replacing: nil), idempotencyKey: idempotencyKey)
        }
        let version = try await versionToReplace(seen, medicationId: dose.medicationId, eventId: update.intakeId)
        return try await skipping(update.intakeId, medicationId: dose.medicationId) {
            try await postIntake(update.wire(replacing: version), idempotencyKey: idempotencyKey)
        }
    }

    /// `PUT /api/medications/{id}/intake/{eventId}`.
    func putEdit(
        _ patch: IntakePatch,
        medicationId: String,
        eventId: String,
        seen: SeenIntake?,
        idempotencyKey: IdempotencyKey
    ) async throws -> MedicationIntake {
        guard let seen, patch.skipped == true, serverChecksEdits else {
            return try await putIntake(medicationId: medicationId, eventId: eventId, patch: patch, idempotencyKey: idempotencyKey)
        }
        var named = patch
        named.expectedSyncVersion = try await versionToReplace(seen, medicationId: medicationId, eventId: eventId)
        let edit = named
        return try await skipping(eventId, medicationId: medicationId) {
            try await putIntake(medicationId: medicationId, eventId: eventId, patch: edit, idempotencyKey: idempotencyKey)
        }
    }

    /// A deliberate skip the server refused because the row changed. The take
    /// that stands there now is named to the person. A row that is skipped is
    /// what was asked for: a repeat after more than the 24 hours the server
    /// remembers its first answer.
    private func skipping(
        _ eventId: String,
        medicationId: String,
        write: () async throws -> MedicationIntake
    ) async throws -> MedicationIntake {
        do {
            return try await write()
        } catch let err as HLError where IntakeUndoPrecondition.isChangedSinceSeen(err) {
            guard let event = try await intakeEvent(id: eventId, medicationId: medicationId) else { throw err }
            if event.skipped {
                return MedicationIntake(
                    id: event.id, medicationId: medicationId, scheduledAt: event.scheduledFor, status: .skipped,
                    syncVersion: event.syncVersion
                )
            }
            guard let takenAt = event.takenAt else { throw err }
            throw MedicationAlreadyTaken(takenAt: takenAt, source: nil)
        }
    }
}
