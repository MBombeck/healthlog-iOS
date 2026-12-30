import Foundation

/// **Build 6.1 — free, back-datable intake logging.**
///
/// The per-medication `POST /api/medications/{id}/intake` route (schema
/// `MedicationIntakeRequest`, `src/lib/validations/medication/intake.ts`) is the
/// one endpoint that logs a dose *without* a pre-existing `IntakeEvent` row and
/// with the full free-form field set: an arbitrary back-dated `takenAt`, an
/// optional `scheduledFor` (the slot the dose belongs to), a deliberate `skipped`
/// flag, an optional `doseTaken` deviation, an optional injection site, and an
/// optional `forceSlotInstant` late-take pin. The route is idempotent on the
/// caller-issued `idempotencyKey` (persisted in the body AND carried as the
/// request header so the server's `withIdempotency` + the `intake_events`
/// UNIQUE-key both dedup a retry / replay).
///
/// **NO `source` field.** The intake schema does not accept a
/// `source`; the server derives provenance from the request context. Sending one
/// would 422 (unknown key stripped) at best and mis-signal intent at worst — the
/// wire body (`MedicationIdIntakeBody`) deliberately carries no such field.
///
/// Lives in its own extension so the actor body stays under the
/// `type_body_length` budget (mirrors `+ReminderIntake`).
public extension MedicationsRepository {
    /// Log a free / back-dated intake against `POST /api/medications/{id}/intake`.
    ///
    /// On a retriable network failure the exact wire body is enqueued on the
    /// outbox under `.logMedicationIntake` (persisted idempotency key), so a dose
    /// logged offline replays exactly-once on the next reachability tick — the
    /// caller can surface the `.queued` state. A non-retriable server error
    /// (typically a 422 schema/slot reject) re-throws without enqueuing.
    ///
    /// - Parameters:
    ///   - medicationId: Server medication-row identifier (path param).
    ///   - scheduledFor: The slot the dose belongs to. `nil` → server defaults it
    ///     to `takenAt` (or `now()`), so a plain back-log needs only `takenAt`.
    ///   - takenAt: When the dose was actually taken. Ignored on a skip. `nil`
    ///     on a taken write → server defaults to `now()`.
    ///   - skipped: `true` logs a deliberate skip (no `takenAt`, no dose/site).
    ///   - doseTaken: Free-text actual-dose deviation (server trims / caps at 50);
    ///     dropped on a skip. Empty → recorded under the configured dose.
    ///   - injectionSite: Optional site for a taken injection dose; dropped on a
    ///     skip and silently ignored server-side for a non-injection med.
    ///   - forceSlotInstant: Optional late-take pin onto a real slot anchor.
    ///   - extraDose: The person chose an extra dose outside the plan.
    func logIntake(
        medicationId: String,
        scheduledFor: Date?,
        takenAt: Date?,
        skipped: Bool,
        doseTaken: String? = nil,
        injectionSite: InjectionSite? = nil,
        forceSlotInstant: Date? = nil,
        extraDose: Bool = false
    ) async throws -> MedicationIntake {
        try await logIntakeReturningSlot(
            medicationId: medicationId,
            scheduledFor: scheduledFor,
            takenAt: takenAt,
            skipped: skipped,
            doseTaken: doseTaken,
            injectionSite: injectionSite,
            forceSlotInstant: forceSlotInstant,
            extraDose: extraDose
        ).intake
    }

    /// ``logIntake(medicationId:scheduledFor:takenAt:skipped:doseTaken:injectionSite:forceSlotInstant:extraDose:)``
    /// with the slot the answer names (`slotInstant`, contract §3.1).
    ///
    /// The slot fields follow ``DoseTakeRule``: the server never binds a
    /// `scheduledFor` that lies ahead of the take, so such a slot goes out
    /// as `forceSlotInstant` (at most six hours ahead) or the take as an
    /// extra dose (`extraDose: true`).
    ///
    /// `plannedSlot` is the dose the plan on this phone gives a take that
    /// names none. It is not sent; while the write waits that dose is done.
    func logIntakeReturningSlot(
        medicationId: String,
        scheduledFor: Date?,
        takenAt: Date?,
        skipped: Bool,
        doseTaken: String? = nil,
        injectionSite: InjectionSite? = nil,
        forceSlotInstant: Date? = nil,
        extraDose: Bool = false,
        plannedSlot: Date? = nil,
        operationID: UUID = UUID(),
        idempotencyKey: IdempotencyKey = IdempotencyKey()
    ) async throws -> LoggedIntake {
        let fields = DoseTakeRule.singleRouteFields(
            scheduledFor: scheduledFor,
            forceSlotInstant: forceSlotInstant,
            takenAt: takenAt,
            skipped: skipped,
            extraDose: extraDose
        )
        // A site / dose override rides only on a TAKEN write; never on a skip
        // (the server would drop it anyway — keep the wire clean).
        let site = skipped ? nil : injectionSite.flatMap(\.serverRawValue)
        let trimmedDose = doseTaken?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDose = skipped ? nil : (trimmedDose?.isEmpty == false ? trimmedDose : nil)
        let body = MedicationIdIntakeBody(
            scheduledFor: fields.scheduledFor,
            takenAt: skipped ? nil : takenAt,
            skipped: skipped,
            idempotencyKey: idempotencyKey.raw,
            injectionSite: site,
            doseTaken: resolvedDose,
            forceSlotInstant: fields.forceSlotInstant,
            extraDose: fields.extraDose ? true : nil
        )
        let payload = try encoder.encode(OutboxQueue.Payloads.LogMedicationIntake(
            medicationId: medicationId,
            body: body,
            plannedSlot: plannedSlot
        ))
        let op = OutboxQueue.Operation(
            id: operationID,
            kind: .logMedicationIntake,
            payload: payload,
            idempotencyKey: idempotencyKey.raw
        )
        let written: LoggedIntake
        do {
            written = try await outbox.writeAhead(op) { [self] in
                try await askAboutTakeIfNeeded(medicationId: medicationId, body: body)
                return try await postIdIntake(
                    medicationId: medicationId,
                    body: body,
                    idempotencyKey: idempotencyKey
                )
            }
        } catch let err as HLError where err.shouldPersistToOutbox {
            await noteQueuedSingleRouteDose(
                medicationId: medicationId, body: body, plannedSlot: plannedSlot, writeKey: idempotencyKey.raw
            )
            throw err
        }
        noteOwnSingleRouteDose(written, writeKey: idempotencyKey.raw)
        // The same ending as a bulk write's: only a slot the server names.
        if case .slot = written.slot, written.intake.status == .taken || written.intake.status == .skipped {
            await OwnDoseWrite.announce(OwnDoseWrite.dose(
                medicationId: written.intake.medicationId, sent: nil, pin: nil,
                answered: written.slot, skipped: written.intake.status == .skipped
            ))
        }
        return written
    }

    /// #366 — a queued write that names its slot resolves it while it
    /// waits, like a queued bulk write: a late dose logged offline after
    /// midnight is not named as open. One that names none resolves the slot the
    /// plan gives it (``IntakeSlotAttribution/certainSlot(takenAt:openSlots:)``).
    private func noteQueuedSingleRouteDose(
        medicationId: String, body: MedicationIdIntakeBody, plannedSlot: Date?, writeKey: String
    ) async {
        guard let slotAt = body.forceSlotInstant ?? body.scheduledFor ?? plannedSlot else { return }
        ownDoseLedger.record(ResolvedDose(
            medicationId: medicationId, slotAt: slotAt, takenAt: body.takenAt, source: "IOS",
            outcome: body.skipped ? .skipped : .taken, origin: ResolvedDose.ownWriteOrigin, writeKey: writeKey, awaitsUpload: true
        ))
        await OwnDoseWrite.announce(OwnDoseWrite.Dose(medicationId: medicationId, slots: [slotAt], taken: !body.skipped))
    }

    /// A skip against a server that would write it over a take.
    private func askAboutTakeIfNeeded(medicationId: String, body: MedicationIdIntakeBody) async throws {
        guard body.skipped, !serverKeepsTakesOverSkips, let slotAt = body.scheduledFor else { return }
        try await requireNoTake(medicationId: medicationId, slotAt: slotAt)
    }

    /// The slot a landed single-route write resolved, noted in the shared
    /// ledger like a bulk write's. Only a slot the server names is noted: an
    /// extra dose resolves none, and an answer without `slotInstant` (a
    /// server before 1.49.0) leaves the ledger as it was.
    private func noteOwnSingleRouteDose(_ written: LoggedIntake, writeKey: String) {
        guard case let .slot(instant) = written.slot,
              written.intake.status == .taken || written.intake.status == .skipped else { return }
        ownDoseLedger.record(ResolvedDose(
            medicationId: written.intake.medicationId,
            slotAt: instant,
            takenAt: written.intake.takenAt,
            source: "IOS",
            intakeId: written.intake.id,
            outcome: written.intake.status == .skipped ? .skipped : .taken,
            origin: ResolvedDose.ownWriteOrigin,
            writeKey: writeKey
        ))
    }

    /// The server put a take that waited on another dose than the queue noted,
    /// or on none: the noted one is open again, reminder included, and the one
    /// it names is done.
    private func tellCorrectedSlot(from noted: ResolvedDose?, to written: LoggedIntake) async {
        guard let noted, written.slot != .unstated else { return }
        let answered = written.slot.resolved(sent: nil)
        if let answered, abs(answered.timeIntervalSince(noted.slotAt)) < 1 { return }
        await OwnDoseWrite.onGivenUp?(
            OwnDoseWrite.Dose(medicationId: noted.medicationId, slots: [noted.slotAt], taken: noted.wasTaken), false
        )
        await OwnDoseWrite.announce(OwnDoseWrite.dose(
            medicationId: noted.medicationId, sent: nil, pin: nil, answered: written.slot,
            skipped: written.intake.status == .skipped
        ))
    }

    /// Outbox replay path — re-POSTs the persisted body under the persisted
    /// idempotency key so the server dedup suppresses a write that may already
    /// have landed before app-kill. Invalidates the intake-aggregate SWR rows
    /// on success (symmetric with `replay` / `replayUpdateIntake`).
    func replayLogIntake(
        medicationId: String,
        body: MedicationIdIntakeBody,
        idempotencyKey: String
    ) async throws -> MedicationIntake {
        let written: LoggedIntake
        do {
            try await askAboutTakeIfNeeded(medicationId: medicationId, body: body)
            written = try await postIdIntake(
                medicationId: medicationId,
                body: body,
                idempotencyKey: IdempotencyKey(raw: idempotencyKey)
            )
        } catch let already as MedicationAlreadyTaken where body.skipped {
            await noteTakeHeld(already, writeKey: idempotencyKey)
            throw already
        }
        // The answer decides where the dose sits, not the note of the queue.
        let noted = ownDoseLedger.read().first { $0.writeKey == idempotencyKey }
        if written.slot != .unstated { ownDoseLedger.settleOwnWrite(writeKey: idempotencyKey, landed: false) }
        noteOwnSingleRouteDose(written, writeKey: idempotencyKey)
        await tellCorrectedSlot(from: noted, to: written)
        let intake = written.intake
        // Mirror `invalidateAfterIntakeReplay()` (private in the actor body):
        // drop the compliance heatmap + dashboard + health-score + today rows.
        await swr?.invalidate(MutationKind.medicationIntakeChange.affectedKeys)
        return intake
    }

    /// The write, and what a pin meets (`+HeldSlot`).
    private func postIdIntake(
        medicationId: String,
        body: MedicationIdIntakeBody,
        idempotencyKey: IdempotencyKey
    ) async throws -> LoggedIntake {
        guard !body.skipped, let slot = body.forceSlotInstant, let takenAt = body.takenAt else {
            return try await sendIdIntake(medicationId: medicationId, body: body, idempotencyKey: idempotencyKey)
        }
        let take = PinnedTake(medicationId: medicationId, slot: slot, takenAt: takenAt, writeKey: body.idempotencyKey)
        return try await settlingPin(take) { row in
            LoggedIntake(
                intake: MedicationIntake(
                    id: row.id, medicationId: medicationId, scheduledAt: row.scheduledFor, takenAt: row.takenAt,
                    status: row.skipped ? .skipped : .taken, syncVersion: row.syncVersion
                ),
                slot: .slot(row.scheduledFor)
            )
        } send: { retry in
            switch retry {
            case nil: try await sendIdIntake(medicationId: medicationId, body: body, idempotencyKey: idempotencyKey)
            case let .pinned(header): try await sendIdIntake(medicationId: medicationId, body: body, idempotencyKey: header)
            case let .byScheduledFor(header):
                try await sendIdIntake(medicationId: medicationId, body: body.unpinned(), idempotencyKey: header)
            }
        }
    }

    /// Shared wire-call for the live + replay paths. The POST returns the raw
    /// Prisma intake row (same shape `postIntake` maps), so decode
    /// `MedicationIntakeWireDTO` and map client-side.
    private func sendIdIntake(
        medicationId: String,
        body: MedicationIdIntakeBody,
        idempotencyKey: IdempotencyKey
    ) async throws -> LoggedIntake {
        let req: APIRequest<MedicationIntakeWireDTO> = try .post(
            "/api/medications/\(medicationId)/intake",
            body: body,
            idempotencyKey: idempotencyKey
        )
        let wire: MedicationIntakeWireDTO
        do {
            wire = try await api.send(req)
        } catch HLError.server(status: 422, IntakeWriteRefusal.forceSlotOccupiedCode?, _) {
            throw IntakePinHeld(takenAt: nil, source: nil)
        }
        // #191: a slot that already held a take answers 200 with the first
        // take and `alreadyTaken: true`. Nothing was written; say so.
        if let already = wire.alreadyTakenError { throw already }
        return LoggedIntake(intake: wire.toDomain(), slot: wire.slot)
    }
}

/// What a single-route write answered: the row, and the slot it is on
/// (`slotInstant`; ``IntakeAnsweredSlot/unstated`` on a server before 1.49.0).
public struct LoggedIntake: Sendable, Equatable {
    public let intake: MedicationIntake
    public let slot: IntakeAnsweredSlot

    public init(intake: MedicationIntake, slot: IntakeAnsweredSlot) {
        self.intake = intake
        self.slot = slot
    }
}
