import Foundation

// **A take pinned onto a dose that has an answer already.**
//
// A take of a dose still to come goes out as a pin (``DoseTakeRule``), and the
// server refuses a pin wherever the dose has any answer but this very take. A
// plain `scheduledFor` it judges finer, and nothing that went well with it may
// be lost to the pin:
//
// * a take the person recorded stands: "already taken at 08:02", and a queued
//   write is done;
// * a skip, a dose the server gave up as missed and one it recorded itself all
//   give way to a take. That row is removed, named by the version just read,
//   and the take goes out again;
// * an instant that is no dose of the plan (the times were changed meanwhile)
//   goes out by `scheduledFor`, and the server places it.
//
// The write stays in the outbox until the last of these steps has landed. Each
// pass looks at the dose anew, so it does not matter where one broke off.

/// The server's refusal of a pin onto an answered dose. `takenAt` is `nil`
/// when no take holds it, and from a server that does not say.
struct IntakePinHeld: Error, Equatable {
    let takenAt: Date?
    let source: String?

    /// Whether a take the person recorded holds the dose.
    var isTake: Bool {
        takenAt != nil && MedicationTakenVia(wire: source) != .auto
    }
}

/// A pinned take: what is needed to find the row in its way.
struct PinnedTake {
    let medicationId: String
    let slot: Date
    let takenAt: Date
    let writeKey: String?
}

extension MedicationsRepository {
    /// How the take goes out once more: under a header of its own, because the
    /// server keeps the refusal under the first one for a day.
    enum PinRetry {
        case pinned(IdempotencyKey)
        case byScheduledFor(IdempotencyKey)
    }

    /// `send` with `nil` is the write as it is. `landed` answers with a row
    /// this very write had left before.
    func settlingPin<Answer>(
        _ take: PinnedTake,
        landed: (PaginatedIntakeEvent) -> Answer,
        send: (PinRetry?) async throws -> Answer
    ) async throws -> Answer {
        let held: IntakePinHeld
        do {
            return try await send(nil)
        } catch let refusal as IntakePinHeld {
            held = refusal
        } catch let error as HLError where Self.isNoDose(error) && take.isDueSoon {
            return try await send(.byScheduledFor(IdempotencyKey()))
        }
        // The take that is there may be this one, moved to another time since.
        let row: PaginatedIntakeEvent?
        do {
            row = try await answer(on: take)
        } catch where held.isTake {
            throw MedicationAlreadyTaken(takenAt: held.takenAt, source: held.source)
        }
        if let row, let key = take.writeKey, row.idempotencyKey == key { return landed(row) }
        if held.isTake { throw MedicationAlreadyTaken(takenAt: held.takenAt, source: held.source) }
        if let row {
            if let takenAt = row.takenAt, !row.skipped, row.autoRecorded != true, MedicationTakenVia(wire: held.source) != .auto {
                throw MedicationAlreadyTaken(takenAt: takenAt, source: held.source)
            }
            do {
                try await deleteRead(row, medicationId: take.medicationId, idempotencyKey: IdempotencyKey())
            } catch let error as HLError where IntakeUndoPrecondition.isChangedSinceSeen(error) {
                throw Self.stillHeld
            }
        }
        do {
            return try await send(.pinned(IdempotencyKey()))
        } catch let again as IntakePinHeld {
            guard again.isTake else { throw Self.stillHeld }
            throw MedicationAlreadyTaken(takenAt: again.takenAt, source: again.source)
        }
    }

    /// The row that answers the dose, the newest doses first.
    private func answer(on take: PinnedTake) async throws -> PaginatedIntakeEvent? {
        var offset = 0
        while true {
            let page: PaginatedIntakeEnvelope
            do {
                page = try await intakeHistory(medicationID: take.medicationId, limit: Self.answersPage, offset: offset)
            } catch HLError.server(status: 404, _, _) {
                // The medication is gone; the take itself gets the answer.
                return nil
            }
            let row = page.events.first {
                abs($0.scheduledFor.timeIntervalSince(take.slot)) <= Self.pinSlop && ($0.skipped || $0.takenAt != nil)
            }
            if let row { return row }
            guard page.events.count == Self.answersPage, let last = page.events.last,
                  last.scheduledFor >= take.slot.addingTimeInterval(-Self.pinSlop) else { return nil }
            offset += Self.answersPage
        }
    }

    private static let answersPage = 100
    /// What the server allows a pin to be off its dose.
    private static let pinSlop: TimeInterval = 60

    /// Somebody else was at the dose in between. The take stays queued.
    private static let stillHeld = HLError.server(
        status: 503, code: IntakeBulkVerdict.unexplainedCode, message: IntakeWriteRefusal.forceSlotOccupiedCode
    )

    private static func isNoDose(_ error: HLError) -> Bool {
        guard case let .server(422, code, message) = error else { return false }
        return code == IntakeWriteRefusal.forceSlotInvalidCode || message == IntakeBulkVerdict.pinInvalidReason
    }
}

private extension PinnedTake {
    /// At most an hour ahead, where `scheduledFor` binds as a rule.
    var isDueSoon: Bool {
        (0 ... DoseTakeRule.dueLead).contains(slot.timeIntervalSince(takenAt))
    }
}
