import Foundation

// **No intake is deleted on the chance.** (review of 1.7.3 and 1.8.0)
//
// An undo sent its DELETE with nothing the server could check, or with the
// version and key of the row it had just read, and took back what someone else
// had recorded there. A delete names one of two things here, and a third does
// not exist:
//
// * the app's own write: its key, or where the server keeps none on the row
//   the version its own answer named;
// * the entry the person looked at and deleted.
//
// A server that knows no condition (before 1.49) is read first, and the row
// has to be exactly that one.

/// An entry as the person saw it in the history.
public struct SeenIntake: Codable, Sendable, Equatable {
    public let takenAt: Date?
    public let skipped: Bool
    /// The version the list carried; the dose history carries none.
    public let syncVersion: Int?

    public init(takenAt: Date?, skipped: Bool, syncVersion: Int?) {
        self.takenAt = takenAt
        self.skipped = skipped
        self.syncVersion = syncVersion
    }

    public init(_ event: PaginatedIntakeEvent) {
        self.init(takenAt: event.takenAt, skipped: event.skipped, syncVersion: event.syncVersion)
    }

    init(_ intake: MedicationIntake) {
        self.init(takenAt: intake.takenAt, skipped: intake.status == .skipped, syncVersion: intake.syncVersion)
    }

    func matches(_ event: PaginatedIntakeEvent) -> Bool {
        if let syncVersion, let now = event.syncVersion { return syncVersion == now }
        guard skipped == event.skipped, (takenAt == nil) == (event.takenAt == nil) else { return false }
        guard let takenAt, let now = event.takenAt else { return true }
        return abs(takenAt.timeIntervalSince(now)) < 1
    }
}

/// What a delete is about.
public enum IntakeDeleteProof: Sendable, Equatable {
    case ownWrite(IntakeUndoPrecondition)
    case seen(SeenIntake)
}

extension MedicationsRepository {
    /// Deletes one entry (`DELETE /api/medications/{id}/intake/{eventId}`).
    /// The proof travels with the outbox row. A row that changed since throws
    /// `409` ``IntakeUndoPrecondition/changedSinceSeenCode``; one that is gone
    /// already is done.
    func deleteIntake(medicationId: String, eventId: String, proof: IntakeDeleteProof, slotAt: Date? = nil) async throws {
        let idempotencyKey = IdempotencyKey()
        let row: OutboxQueue.Payloads.DeleteIntake = switch proof {
        case let .ownWrite(expected):
            .init(
                medicationId: medicationId, eventId: eventId, expectedSyncVersion: expected.syncVersion,
                expectedIdempotencyKey: expected.idempotencyKey, slotAt: slotAt
            )
        case let .seen(seen):
            .init(medicationId: medicationId, eventId: eventId, seen: seen, slotAt: slotAt)
        }
        let op = try OutboxQueue.Operation(kind: .deleteIntake, payload: encoder.encode(row), idempotencyKey: idempotencyKey.raw)
        try await outbox.writeAhead(op) { [self] in
            try await delete(row, queuedAt: nil, idempotencyKey: idempotencyKey)
        }
    }

    /// The outbox's turn. Changed since means somebody else's state stands:
    /// that ends the row, and the next read shows it.
    func replayDeleteIntake(_ row: OutboxQueue.Payloads.DeleteIntake, queuedAt: Date, idempotencyKey: String) async throws {
        do {
            try await delete(row, queuedAt: queuedAt, idempotencyKey: IdempotencyKey(raw: idempotencyKey))
        } catch let err as HLError where IntakeUndoPrecondition.isChangedSinceSeen(err) {
            HLLog.outbox.info("a queued intake delete found the row changed and left it")
        }
        await swr?.invalidate(MutationKind.medicationIntakeChange.affectedKeys)
    }

    private func delete(_ row: OutboxQueue.Payloads.DeleteIntake, queuedAt: Date?, idempotencyKey: IdempotencyKey) async throws {
        let expected = row.expected ?? row.seen?.syncVersion.flatMap { IntakeUndoPrecondition(syncVersion: $0, idempotencyKey: nil) }
        if let expected, serverChecksDeletes {
            return try await sendDelete(
                medicationId: row.medicationId,
                eventId: row.eventId,
                expected: expected,
                idempotencyKey: idempotencyKey
            )
        }
        guard let event = try await intakeEvent(id: row.eventId, medicationId: row.medicationId) else { return }
        guard isProven(row, event: event, queuedAt: queuedAt) else { throw IntakeUndoPrecondition.changedSinceSeenNotice }
        try await deleteRead(event, medicationId: row.medicationId, idempotencyKey: idempotencyKey)
    }

    private func isProven(_ row: OutboxQueue.Payloads.DeleteIntake, event: PaginatedIntakeEvent, queuedAt: Date?) -> Bool {
        if let expected = row.expected {
            if let key = expected.idempotencyKey { return key == event.idempotencyKey }
            return expected.syncVersion == event.syncVersion
        }
        if let seen = row.seen { return seen.matches(event) }
        // Queued by a build up to 1.8.0 without a word on what it was about:
        // only a row nobody has touched since.
        guard let queuedAt, let updatedAt = event.updatedAt else { return false }
        return updatedAt <= queuedAt
    }

    var serverChecksDeletes: Bool {
        MedicationCapabilities.isOpen(.undoPrecondition, defaults: capabilityDefaults)
    }

    /// Deletes a row that was read right before and proven to be the one.
    func deleteRead(_ event: PaginatedIntakeEvent, medicationId: String, idempotencyKey: IdempotencyKey) async throws {
        try await sendDelete(
            medicationId: medicationId, eventId: event.id,
            expected: IntakeUndoPrecondition(syncVersion: event.syncVersion, idempotencyKey: event.idempotencyKey),
            idempotencyKey: idempotencyKey
        )
    }

    /// The only place an intake delete leaves the app
    /// (`UnconditionalIntakeDeleteGuardTests`).
    private func sendDelete(
        medicationId: String,
        eventId: String,
        expected: IntakeUndoPrecondition?,
        idempotencyKey: IdempotencyKey
    ) async throws {
        let req = APIRequest<EmptyResponse>(
            method: .delete,
            path: "/api/medications/\(medicationId)/intake/\(eventId)",
            query: expected?.queryItems(capabilities: capabilityDefaults) ?? [],
            idempotencyKey: idempotencyKey
        )
        do {
            _ = try await api.send(req)
        } catch HLError.server(status: 404, _, _) {
            // Gone already, which is what was asked for.
        }
    }

    /// One live entry as the server has it; `nil` when there is none.
    func intakeEvent(id: String, medicationId: String) async throws -> PaginatedIntakeEvent? {
        var offset = 0
        while true {
            let page: PaginatedIntakeEnvelope
            do {
                page = try await intakeHistory(medicationID: medicationId, limit: Self.intakePage, offset: offset)
            } catch HLError.server(status: 404, _, _) {
                // The medication is gone, and its intakes with it.
                return nil
            }
            if let event = page.events.first(where: { $0.id == id }) { return event }
            guard page.events.count == Self.intakePage else { return nil }
            offset += Self.intakePage
        }
    }

    /// The server's largest page.
    private static let intakePage = 500
}
