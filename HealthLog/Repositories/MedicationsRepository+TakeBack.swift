import Foundation

// **A take that may have landed is taken back on the server too.**
//
// "Taken" times out, "Undo" follows at once. The take waits in the outbox, and
// the server may already have it. Dropped from the queue only, it stayed taken
// on the server; left there, it went out again after the undo.
//
// The undo of such a mark is a write of its own (`.undoUnansweredIntake`). It
// never sends the take again: the route by row keeps no key, so a repeat would
// write over a take another device made since, and after 24 hours a repeat by
// slot could create a dose. It reads what the server has, finds the one intake
// this tap wrote, and deletes exactly that version of it.

/// One take or skip this device wrote: what its undo has to prove. Without an
/// answer (`syncVersion` is then `nil`) the server may have it or not.
public struct UnansweredIntake: Codable, Sendable, Equatable {
    public let medicationId: String
    /// The key the mark went out under.
    public let writeKey: String
    /// The row it was written to; `nil` for a write by slot or a free intake.
    public var rowId: String?
    /// The dose it answered; `nil` for an extra dose.
    public var slotAt: Date?
    /// When the dose was taken; `nil` for a skip, or where it was not noted.
    public var takenAt: Date?
    public var skipped = false
    /// The server keeps ``writeKey`` on the row (every route; the one by row
    /// since 1.51).
    public var keyIsOnRow = true
    /// The server answered the write, and with this version of the row.
    public var isAnswered = false
    public var syncVersion: Int?
    /// What the row said before, when the undo has to write that again; `nil`
    /// deletes it.
    public var before: Before?

    /// ``MedicationIntake`` as far as an undo restores it.
    public struct Before: Codable, Sendable, Equatable {
        public let status: IntakeStatus
        public let takenAt: Date?
        public let scheduledFor: Date
        public let snoozedUntil: Date?
        /// The mark had set an injection site of its own.
        public let clearsSite: Bool

        /// Seconds, not the queue's ISO text: that one drops the fraction, and
        /// the time of a take has to come back as it was.
        private enum CodingKeys: String, CodingKey {
            case status, takenAt, scheduledFor, snoozedUntil, clearsSite
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            status = try c.decode(IntakeStatus.self, forKey: .status)
            takenAt = try c.decodeIfPresent(Double.self, forKey: .takenAt).map(Date.init(timeIntervalSince1970:))
            scheduledFor = try Date(timeIntervalSince1970: c.decode(Double.self, forKey: .scheduledFor))
            snoozedUntil = try c.decodeIfPresent(Double.self, forKey: .snoozedUntil).map(Date.init(timeIntervalSince1970:))
            clearsSite = try c.decode(Bool.self, forKey: .clearsSite)
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(status, forKey: .status)
            try c.encodeIfPresent(takenAt?.timeIntervalSince1970, forKey: .takenAt)
            try c.encode(scheduledFor.timeIntervalSince1970, forKey: .scheduledFor)
            try c.encodeIfPresent(snoozedUntil?.timeIntervalSince1970, forKey: .snoozedUntil)
            try c.encode(clearsSite, forKey: .clearsSite)
        }

        init(_ row: MedicationIntake, clearsSite: Bool) {
            status = row.status
            takenAt = row.takenAt
            scheduledFor = row.scheduledAt
            snoozedUntil = row.snoozedUntil
            self.clearsSite = clearsSite
        }
    }

    /// The server's answer to the write.
    func answered(_ rowId: String?, _ syncVersion: Int?) -> UnansweredIntake {
        var mark = self
        mark.isAnswered = true
        mark.rowId = rowId ?? mark.rowId
        mark.syncVersion = syncVersion
        return mark
    }

    /// What a delete of an answered mark may name: never anything read later.
    var ownProof: IntakeUndoPrecondition? {
        guard isAnswered else { return nil }
        return IntakeUndoPrecondition(syncVersion: syncVersion, idempotencyKey: keyIsOnRow ? writeKey : nil)
    }

    /// The dose as it orders writes, by its row and by its slot.
    var orderKeys: Set<String> {
        var keys: Set<String> = []
        if let rowId { keys.insert("intake:\(rowId)") }
        if let slotAt { keys.insert(Self.doseKey(medicationId, slotAt)) }
        return keys
    }

    static func doseKey(_ medicationId: String, _ slotAt: Date) -> String {
        "dose:\(medicationId)|\(Int((slotAt.timeIntervalSince1970 / 60).rounded()))"
    }

    /// Whether `event` is what this mark wrote, unchanged: the row still has
    /// the version of the app's own answer. Without an answer the key says so
    /// where the server keeps it, else the instant of the tap has to match; a
    /// skip on such a server cannot be told from someone else's.
    func wrote(_ event: PaginatedIntakeEvent) -> Bool {
        guard event.skipped == skipped else { return false }
        if isAnswered, let syncVersion, let now = event.syncVersion { return event.id == rowId && now == syncVersion }
        if keyIsOnRow {
            return event.idempotencyKey == writeKey && (skipped || takenAt.map { isInstant($0, of: event) } ?? true)
        }
        return takenAt.map { isInstant($0, of: event) } ?? false
    }

    private func isInstant(_ instant: Date, of event: PaginatedIntakeEvent) -> Bool {
        event.takenAt.map { abs($0.timeIntervalSince(instant)) < 1 } ?? false
    }
}

extension OutboxQueue.Operation {
    /// The take or skip this row records or takes back; `nil` for every other
    /// kind, and for a row by id an older build queued without its dose.
    var intakeMark: UnansweredIntake? {
        let decoder = JSONDecoder.hlDefault
        switch kind {
        case .undoUnansweredIntake:
            return try? decoder.decode(UnansweredIntake.self, from: payload)
        case .logMedicationIntake:
            guard let logged = try? decoder.decode(OutboxQueue.Payloads.LogMedicationIntake.self, from: payload) else { return nil }
            return UnansweredIntake(
                medicationId: logged.medicationId, writeKey: idempotencyKey,
                slotAt: logged.body.forceSlotInstant ?? logged.body.scheduledFor, takenAt: logged.body.takenAt,
                skipped: logged.body.skipped
            )
        case .takeMedication:
            if let entry = (try? decoder.decode(OutboxQueue.Payloads.ReminderIntake.self, from: payload))?.entry {
                return UnansweredIntake(
                    medicationId: entry.medicationId, writeKey: idempotencyKey,
                    slotAt: entry.forceSlotInstant ?? entry.scheduledFor, takenAt: entry.takenAt,
                    skipped: entry.skipped
                )
            }
            guard let update = try? decoder.decode(MedicationsRepository.IntakeUpdate.self, from: payload),
                  let dose = update.dose else { return nil }
            return UnansweredIntake(
                medicationId: dose.medicationId, writeKey: idempotencyKey, rowId: update.intakeId, slotAt: dose.slotAt,
                takenAt: update.status == IntakeStatus.taken.rawValue ? update.takenAt : nil,
                skipped: update.status == IntakeStatus.skipped.rawValue, keyIsOnRow: update.keyIsOnRow == true
            )
        default:
            return nil
        }
    }

    /// The dose the plan gave a queued take that names none.
    var plannedSlot: Date? {
        guard kind == .logMedicationIntake else { return nil }
        return (try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.LogMedicationIntake.self, from: payload))?.plannedSlot
    }

    /// What orders the writes of one dose: a take, its undo and the next take.
    var doseOrderKeys: Set<String> {
        if kind == .deleteIntake {
            guard let delete = try? JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.DeleteIntake.self, from: payload),
                  let slotAt = delete.slotAt else { return [] }
            return [UnansweredIntake.doseKey(delete.medicationId, slotAt)]
        }
        guard kind == .undoUnansweredIntake || OutboxQueue.takeKinds.contains(kind) else { return [] }
        return intakeMark?.orderKeys ?? []
    }
}

extension [OutboxQueue.Operation] {
    /// The rows a pass works through: a take or skip whose undo is in the
    /// queue is not sent again and holds nothing up; the undo withdraws it.
    func leavingOutTakenBack() -> Self {
        let takenBack = Set(filter { $0.kind == .undoUnansweredIntake }.compactMap(\.intakeMark?.writeKey))
        guard !takenBack.isEmpty else { return self }
        return filter { !(OutboxQueue.takeKinds.contains($0.kind) && takenBack.contains($0.idempotencyKey)) }
    }
}

extension OutboxQueue {
    /// Whether an earlier change of one of these doses still waits that a take
    /// must not overtake: an undo, which deletes what it finds, or an edit,
    /// which writes the older state over it.
    func changeWaits(on keys: Set<String>) async -> Bool {
        await waits([.undoUnansweredIntake, .deleteIntake, .updateIntake], on: keys)
    }

    /// Whether an undo waits that will delete the row of one of these doses.
    func undoWaits(on keys: Set<String>) async -> Bool {
        await waits([.undoUnansweredIntake, .deleteIntake], on: keys)
    }

    private func waits(_ kinds: Set<Operation.Kind>, on keys: Set<String>) async -> Bool {
        guard !keys.isEmpty else { return false }
        return await waiting(kinds).contains { !$0.orderKeys.isDisjoint(with: keys) }
    }

    /// The person's rows of these kinds that will still be sent.
    private func waiting(_ kinds: Set<Operation.Kind>) async -> [Operation] {
        let user = currentOwnerProvider()
        let rows = await (try? resolvedStore().rows(ofKinds: Set(kinds.map(\.rawValue)))) ?? []
        return rows.filter { !$0.deadLettered }.map(Operation.init(from:)).filter {
            !$0.delivered && $0.belongs(to: user) && $0.holdReason(maxAttempts: OutboxReplayService.defaultMaxAttempts) == nil
        }
    }

    /// The takes that wait and stand for no dose here: the plan could not say
    /// which one, or the person chose an extra dose.
    func takesWithoutSlot() async -> [MedicationsRepository.TakeWithoutSlot] {
        await waiting([.logMedicationIntake]).compactMap { op in
            guard let logged = try? JSONDecoder.hlDefault.decode(Payloads.LogMedicationIntake.self, from: op.payload),
                  !logged.body.skipped, let takenAt = logged.body.takenAt, logged.plannedSlot == nil,
                  logged.body.forceSlotInstant ?? logged.body.scheduledFor == nil else { return nil }
            return .init(medicationId: logged.medicationId, takenAt: takenAt, isExtra: logged.body.extraDose == true)
        }
    }

    /// The doses whose take or skip will be gone once the queue is sent.
    func dosesOfWaitingDeletes() async -> [MedicationsRepository.IntakeUpdate.RowDose] {
        await waiting([.undoUnansweredIntake, .deleteIntake]).compactMap { op in
            if let mark = op.intakeMark {
                guard mark.before.map({ $0.status == .pending || $0.status == .snoozed }) ?? true else { return nil }
                return mark.slotAt.map { .init(medicationId: mark.medicationId, slotAt: $0) }
            }
            let delete = try? JSONDecoder.hlDefault.decode(Payloads.DeleteIntake.self, from: op.payload)
            return delete.flatMap { delete in delete.slotAt.map { .init(medicationId: delete.medicationId, slotAt: $0) } }
        }
    }
}

extension MedicationsRepository {
    /// What became of a mark that was taken back.
    enum TakeBack: Equatable {
        /// The server has taken it back.
        case done
        /// It never left the device; nothing is sent.
        case neverSent
        /// The server may have it: the undo waits in the outbox and goes out
        /// with the next pass.
        case queued
    }

    /// How long the server may still be writing a mark whose answer was lost:
    /// it gives up on a request of its own after two minutes.
    static let unansweredSettleTime: TimeInterval = 3 * 60

    /// The newest queued take or skip of the dose `row` stands for.
    func waitingMark(of row: MedicationIntake) async -> UnansweredIntake? {
        let keys: Set = ["intake:\(row.id)", UnansweredIntake.doseKey(row.medicationId, row.doseState?.slotInstant ?? row.scheduledAt)]
        let waiting = await outbox.snapshot.last { op in
            guard OutboxQueue.takeKinds.contains(op.kind), !op.delivered else { return false }
            return !op.doseOrderKeys.isDisjoint(with: keys)
                || op.plannedSlot
                .map { keys.contains(UnansweredIntake.doseKey(row.medicationId, $0)) && op.intakeMark?.medicationId == row.medicationId
                }
                ?? false
        }
        var mark = waiting?.intakeMark
        if let slotAt = waiting?.plannedSlot, mark?.slotAt == nil { mark?.slotAt = slotAt }
        return mark
    }

    /// **The one undo of a take or skip.** An answered mark goes back at once
    /// where the server checks the condition itself; everything else goes
    /// through ``takeBack(_:)``, which reads first.
    func undo(_ mark: UnansweredIntake) async throws -> TakeBack {
        guard mark.isAnswered, let rowId = mark.rowId else { return try await takeBack(mark) }
        if let before = mark.before {
            guard let version = mark.syncVersion, serverChecksEdits else { return try await takeBack(mark) }
            let patch = Self.restoring(before, expecting: version)
            let restored: String
            do {
                restored = try await updateIntake(
                    medicationId: mark.medicationId, eventId: rowId, patch: patch, replacesTake: true, slotAt: mark.slotAt
                ).id
            } catch let err as HLError where err.shouldPersistToOutbox {
                try? await snoozeAgain(before, mark: mark, rowId: rowId)
                throw err
            }
            try? await snoozeAgain(before, mark: mark, rowId: restored)
            return .done
        }
        guard let proof = mark.ownProof, serverChecksDeletes else { return try await takeBack(mark) }
        try await deleteIntake(medicationId: mark.medicationId, eventId: rowId, proof: .ownWrite(proof), slotAt: mark.slotAt)
        return .done
    }

    private func snoozeAgain(_ before: UnansweredIntake.Before, mark: UnansweredIntake, rowId: String) async throws {
        guard let until = before.runningSnooze() else { return }
        _ = try await record(
            intake: rowId, status: .snoozed, dose: mark.slotAt.map { .init(medicationId: mark.medicationId, slotAt: $0) },
            snoozedUntil: until
        )
    }

    var serverChecksEdits: Bool {
        MedicationCapabilities.isOpen(.editPrecondition, defaults: capabilityDefaults)
    }

    /// The edit that makes a row `before` again: its status, the time of the
    /// take and its slot. The amount and who recorded it stay on the row
    /// through every mark.
    private static func restoring(_ before: UnansweredIntake.Before, expecting version: Int?) -> IntakePatch {
        var patch = IntakePatch(
            status: before.status.rawValue, skipped: before.status == .skipped,
            takenAtField: (before.status == .taken ? before.takenAt : nil).map { .value($0) } ?? .null,
            injectionSite: before.clearsSite ? .null : .absent
        )
        patch.scheduledFor = before.scheduledFor
        patch.expectedSyncVersion = version
        return patch
    }

    /// Whether the server keeps the key of a write by row on the row.
    var serverKeepsStatusKeys: Bool {
        MedicationCapabilities.isOpen(.statusAlreadyTaken, defaults: capabilityDefaults)
    }

    /// Whether a take of this dose has to be written by its slot: an undo that
    /// waits will delete the row the take would have named.
    func undoWaits(medicationId: String, slotAt: Date, rowId: String) async -> Bool {
        await outbox.undoWaits(on: [UnansweredIntake.doseKey(medicationId, slotAt), "intake:\(rowId)"])
    }

    /// A take in the queue that no dose of the plan is settled by. A rolling
    /// plan counts on from it all the same.
    struct TakeWithoutSlot: Equatable {
        let medicationId: String
        let takenAt: Date
        /// The person chose it; otherwise the server will say which dose it is.
        let isExtra: Bool
    }

    /// ``OutboxQueue/takesWithoutSlot()``.
    func takesWithoutSlot() async -> [TakeWithoutSlot] {
        await outbox.takesWithoutSlot()
    }

    /// ``OutboxQueue/dosesOfWaitingDeletes()``.
    func dosesOfWaitingDeletes() async -> [IntakeUpdate.RowDose] {
        await outbox.dosesOfWaitingDeletes()
    }

    /// Takes back a mark without an answer. The undo is stored first, then the
    /// mark is withdrawn: after a crash in between the pass leaves the mark to
    /// its undo (``Swift/Array/leavingOutTakenBack()``) and never sends it again.
    func takeBack(_ mark: UnansweredIntake) async throws -> TakeBack {
        let undo = try OutboxQueue.Operation(kind: .undoUnansweredIntake, payload: encoder.encode(mark))
        do {
            try await outbox.enqueue(undo)
        } catch {
            throw HLError.notPersisted(LogSanitizer.redact(String(describing: error)))
        }
        if await withdrawQueuedTake(idempotencyKey: mark.writeKey) == .withdrawn(mayHaveLanded: false) {
            // Left behind, it would find nothing to delete.
            try? await outbox.remove(id: undo.id)
            return .neverSent
        }
        await outbox.requestReplay()
        return .queued
    }

    /// Withdraws a queued mark, found by the key it was queued under.
    @discardableResult
    func withdrawQueuedTake(idempotencyKey: String) async -> OutboxQueue.PendingWithdrawal {
        await outbox.withdrawPending { op in
            OutboxQueue.takeKinds.contains(op.kind) && op.idempotencyKey == idempotencyKey
        }
    }

    /// The outbox's turn. Nothing here writes an intake, at any age.
    func replayTakeBack(_ mark: UnansweredIntake, queuedAt: Date, idempotencyKey: String, now: Date = .now) async throws {
        switch await withdrawQueuedTake(idempotencyKey: mark.writeKey) {
        case .withdrawn(mayHaveLanded: false):
            return
        case .goingOut:
            throw HLError.network(.timeout)
        case .withdrawn, .absent:
            break
        }
        guard let event = try await recordedIntake(of: mark) else {
            // Its answer was lost, not necessarily the write: ask once more
            // when the server must be through with it.
            guard mark.isAnswered || now.timeIntervalSince(queuedAt) >= Self.unansweredSettleTime else { throw HLError.network(.timeout) }
            // Somebody else's state stands; the next read shows it.
            await swr?.invalidate(MutationKind.medicationIntakeChange.affectedKeys)
            return
        }
        do {
            // The server answers a repeated key with its first answer for 24
            // hours, a refusal too. A later pass that read a newer version
            // asks something new.
            let key = IdempotencyKey(raw: idempotencyKey + (event.syncVersion.map { ".v\($0)" } ?? ""))
            if let before = mark.before {
                // The snooze first: it lives on the medication, and once the
                // row is back this mark is no longer found on it.
                if let until = before.runningSnooze(now: now) {
                    _ = try await postIntake(
                        IntakeUpdate(intakeId: event.id, status: IntakeStatus.snoozed.rawValue, takenAt: now, snoozedUntil: until),
                        idempotencyKey: IdempotencyKey(raw: idempotencyKey + ".snooze")
                    )
                }
                _ = try await putIntake(
                    medicationId: mark.medicationId, eventId: event.id,
                    patch: Self.restoring(before, expecting: serverChecksEdits ? event.syncVersion : nil), idempotencyKey: key
                )
            } else {
                try await deleteRead(event, medicationId: mark.medicationId, idempotencyKey: key)
            }
        } catch HLError.server(status: 404, _, _) {
            // Gone meanwhile.
        } catch let err as HLError where IntakeUndoPrecondition.isChangedSinceSeen(err) {
            // Changed between the read and the write: the next pass looks
            // again and leaves it alone if it is someone else's now.
            throw HLError.network(.timeout)
        }
        await swr?.invalidate(MutationKind.medicationIntakeChange.affectedKeys)
    }

    /// The live intake `mark` wrote, or `nil`. Newest first, one page of the
    /// server's largest size.
    private func recordedIntake(of mark: UnansweredIntake) async throws -> PaginatedIntakeEvent? {
        let req: APIRequest<PaginatedIntakeEnvelope> = .get(
            "/api/medications/\(mark.medicationId)/intake",
            query: [
                ("limit", "500"),
                ("offset", "0"),
                ("sortBy", mark.skipped ? "scheduledFor" : "takenAt"),
                ("sortDir", "desc"),
                ("status", mark.skipped ? "skipped" : "taken")
            ]
        )
        do {
            return try await api.send(req).events.first(where: mark.wrote)
        } catch HLError.server(status: 404, _, _) {
            // The medication is gone, and its intakes with it.
            return nil
        }
    }
}

extension UnansweredIntake.Before {
    /// The end of a snooze that has not run out.
    func runningSnooze(now: Date = .now) -> Date? {
        snoozedUntil.flatMap { status == .snoozed && $0 > now ? $0 : nil }
    }
}
