import Foundation

/// v0.5.3 F-4 — reminder-driven intake path for the
/// `MEDICATION_REMINDER` notification action handler. Lives in an
/// extension so the actor body stays under the SwiftLint type-body
/// length budget (350 lines, comments + whitespace excluded). Semantic
/// home is still `MedicationsRepository` — the bulk-intake endpoint
/// only routes through here because the action handler has no
/// pre-existing `IntakeEvent` row to PATCH.
public extension MedicationsRepository {
    /// Wire body entry for `POST /api/medications/intake/bulk`. Surfaces
    /// the single-row reminder-driven intake path — the action handler
    /// on a `MEDICATION_REMINDER` push has `medicationId` +
    /// `scheduledFor` in the payload but **no** `intakeId` (the server
    /// only pre-creates an `IntakeEvent` row on the missed-dose / RED
    /// phase, not at the regular reminder fire time). The bulk endpoint
    /// accepts a `(medicationId, scheduledFor, takenAt?, skipped?,
    /// idempotencyKey?)` tuple and idempotently
    /// inserts-or-returns-existing.
    struct BulkIntakeEntry: Codable, Sendable {
        public let medicationId: String
        /// ISO-8601 timestamp the dose was due. Server defaults to
        /// `now()` when nil — but we always send the scheduled-for to
        /// keep history rows aligned with the schedule.
        public let scheduledFor: Date?
        /// Set when the user reports "Genommen" — server marks the row
        /// as taken at this timestamp.
        public let takenAt: Date?
        /// Set when the user reports "Übersprungen".
        public let skipped: Bool
        /// Idempotency hint — the server's
        /// `intake_events.idempotency_key` has a UNIQUE index, so a
        /// duplicate POST after a transient retry returns the existing
        /// row rather than inserting a second time.
        public let idempotencyKey: String?
        /// **v1.8.5 — optional injection-site (server enum string).** Server
        /// persists it only on a taken entry for an injection medication with
        /// tracking on + site in the effective set; otherwise silently dropped
        /// (the dose still records). Out-of-set on bulk → that entry is
        /// reported `skipped` (`injection_site_not_allowed`).
        public let injectionSite: String?
        /// **H6 / v1.16.4 — per-intake actual-dose override** (server
        /// `doseTaken`, free text ≤50 chars). Persisted only on a taken
        /// (non-skipped) entry; `nil` records the take under the configured
        /// dose. Default-tolerant decode keeps older outbox payloads replayable.
        public let doseTaken: String?
        /// **v1.28 — Apple Health dose provenance.** `"APPLE_HEALTH"`
        /// when this entry mirrors a HealthKit dose event. Both-or-neither with
        /// ``externalId``; omitted (nil) on the app-managed reminder path so its
        /// wire body is byte-unchanged. Decode-tolerant / optional.
        public let source: String?
        /// **v1.28 — the HK dose-event UUID (≤128).** Drives
        /// first-write-wins dedup so an Apple dose re-sync is idempotent.
        /// Both-or-neither with ``source``.
        public let externalId: String?
        /// **D3 #6 — the pin onto the account slot** (`forceSlotInstant`) of
        /// a take booked away from the account zone
        /// (``MedicationReminderSlot/booking(deliveredAt:deviceTimeZone:accountTimeZone:)``).
        /// Optional on decode, so an older outbox entry replays unchanged.
        public let forceSlotInstant: Date?

        public init(
            medicationId: String,
            scheduledFor: Date?,
            takenAt: Date?,
            skipped: Bool,
            idempotencyKey: String?,
            injectionSite: String? = nil,
            doseTaken: String? = nil,
            source: String? = nil,
            externalId: String? = nil,
            forceSlotInstant: Date? = nil
        ) {
            self.medicationId = medicationId
            self.scheduledFor = scheduledFor
            self.takenAt = takenAt
            self.skipped = skipped
            self.idempotencyKey = idempotencyKey
            self.injectionSite = injectionSite
            self.doseTaken = doseTaken
            self.source = source
            self.externalId = externalId
            self.forceSlotInstant = forceSlotInstant
        }

        /// The same take, with the pinned dose named by `scheduledFor`.
        func unpinned() -> Self {
            .init(
                medicationId: medicationId, scheduledFor: forceSlotInstant ?? scheduledFor, takenAt: takenAt, skipped: skipped,
                idempotencyKey: idempotencyKey, injectionSite: injectionSite, doseTaken: doseTaken, source: source, externalId: externalId
            )
        }

        /// Build an Apple-Health dose entry from a HK dose record
        /// targeting a mirrored medication. Returns `nil` for a dose whose log
        /// status is neither taken nor skipped (not imported by contract). A
        /// `taken` entry carries `takenAt`; a `skipped` entry sets `skipped:true`.
        /// No `idempotencyKey` — the server dedups on `(source, externalId)`.
        ///
        /// **`scheduledFor`, server v1.42.4 (HealthLog#1221).** It is the dose
        /// event's own scheduled date when Health has one, and the event's own
        /// time for an unscheduled (extra, as-needed) dose. The server reads it
        /// to tell an edit from an extra dose: a record whose `scheduledFor`
        /// names a slot within a minute is that slot's dose recorded again,
        /// one without is another dose and never takes the slot from the dose
        /// already on it (`slotHeldByAnotherDose` / `isAnotherDose` in
        /// `src/lib/medications/scheduling/slot-upsert.ts` at `v1.42.4`).
        /// ``AppleHealthDoseRecord/occurrenceDate(scheduledDate:sampleStart:)``
        /// is where the two cases are told apart.
        public static func appleHealth(
            dose: AppleHealthDoseRecord,
            mirroredMedicationId: String
        ) -> BulkIntakeEntry? {
            switch dose.logStatus {
            case .taken:
                BulkIntakeEntry(
                    medicationId: mirroredMedicationId,
                    scheduledFor: dose.scheduledAt,
                    takenAt: dose.takenAt ?? dose.scheduledAt,
                    skipped: false,
                    idempotencyKey: nil,
                    doseTaken: dose.doseText,
                    source: IntakeSource.appleHealth.wireValue,
                    externalId: dose.externalId
                )
            case .skipped:
                BulkIntakeEntry(
                    medicationId: mirroredMedicationId,
                    scheduledFor: dose.scheduledAt,
                    takenAt: nil,
                    skipped: true,
                    idempotencyKey: nil,
                    source: IntakeSource.appleHealth.wireValue,
                    externalId: dose.externalId
                )
            case .other:
                nil
            }
        }
    }

    /// Reminder-driven intake. Called from the `MEDICATION_REMINDER`
    /// notification action handler — the user tapped "Genommen" or
    /// "Übersprungen" on the banner / lock-screen, and we record the
    /// dose against the server without needing a pre-existing
    /// `IntakeEvent` row. Idempotency-key persists through APIClient
    /// retry **and** the outbox replay, so a backgrounded action with
    /// no network still lands exactly-once on the next reachability
    /// tick.
    ///
    /// - Parameters:
    ///   - medicationId: Server medication-row identifier.
    ///   - scheduledFor: When the dose was originally due. Server uses
    ///     this as the row's `scheduledFor` column — keeps the row
    ///     aligned with the recurring schedule so compliance
    ///     aggregation still works.
    ///   - status: `.taken` or `.skipped` only. Other statuses are
    ///     rejected here (the bulk endpoint cannot express `pending` or
    ///     `snoozed`; snooze is a client-only re-schedule).
    ///   - takenAt: Wall-clock when the user pressed "Genommen".
    ///     Defaults to `.now`. Ignored when `status == .skipped`.
    /// - Throws: `HLError` from the underlying APIClient. Retriable
    ///   errors are enqueued on the outbox before re-throwing — caller
    ///   can surface the `.queued` state to the UI.
    @discardableResult
    func recordFromReminder(
        medicationId: String,
        scheduledFor: Date,
        status: IntakeStatus,
        takenAt: Date = .now,
        injectionSite: InjectionSite? = nil,
        doseTaken: String? = nil,
        forceSlotInstant: Date? = nil,
        operationID: UUID = UUID(),
        idempotencyKey: IdempotencyKey = IdempotencyKey()
    ) async throws -> String? {
        try await recordFromReminderReturningReceipt(
            medicationId: medicationId,
            scheduledFor: scheduledFor,
            status: status,
            takenAt: takenAt,
            injectionSite: injectionSite,
            doseTaken: doseTaken,
            forceSlotInstant: forceSlotInstant,
            operationID: operationID,
            idempotencyKey: idempotencyKey
        )?.rowID
    }

    /// ``recordFromReminder(medicationId:scheduledFor:status:takenAt:injectionSite:doseTaken:operationID:idempotencyKey:)``
    /// with the row's `syncVersion`, for the app's own undo (#191).
    @discardableResult
    func recordFromReminderReturningReceipt(
        medicationId: String,
        scheduledFor: Date,
        status: IntakeStatus,
        takenAt: Date = .now,
        injectionSite: InjectionSite? = nil,
        doseTaken: String? = nil,
        forceSlotInstant: Date? = nil,
        operationID: UUID = UUID(),
        idempotencyKey: IdempotencyKey = IdempotencyKey(),
        aheadSlotPolicy: BulkAheadSlotPolicy = .current
    ) async throws -> ReminderIntakeReceipt? {
        guard status == .taken || status == .skipped else {
            throw HLError.server(
                status: 422,
                code: "medications.intake.status_not_writable",
                message: "Only taken or skipped reminder dispositions can be recorded."
            )
        }
        if status == .skipped { try requireNoKnownTake(medicationId: medicationId, slotAt: scheduledFor) }
        // Server 1.49.0 (#191): which field names the dose, and whether
        // the bulk route can say it at all.
        var pin = forceSlotInstant
        if status == .taken {
            switch aheadSlotPolicy.route(slot: scheduledFor, takenAt: takenAt, callerPin: forceSlotInstant) {
            case let .bulk(rulePin):
                pin = rulePin
            case .singleRouteExtraDose:
                return try await recordExtraDoseFromReminder(
                    medicationId: medicationId, takenAt: takenAt, injectionSite: injectionSite,
                    doseTaken: doseTaken, operationID: operationID, idempotencyKey: idempotencyKey
                )
            }
        }
        // The caller may hold the key: an undo sends it back as
        // `expectedIdempotencyKey` (#191).
        // v1.8.5 — only a TAKEN entry carries a site.
        let site = status == .taken ? injectionSite.flatMap(\.serverRawValue) : nil
        // The actual-dose override is meaningful only on a taken entry
        // (the server drops it on a skip); trim empties to nil so an empty
        // field records under the configured dose, not a blank string.
        let resolvedDose = status == .taken ? doseTaken?.trimmedNonEmpty : nil
        let entry = BulkIntakeEntry(
            medicationId: medicationId,
            scheduledFor: scheduledFor,
            takenAt: status == .taken ? takenAt : nil,
            skipped: status == .skipped,
            idempotencyKey: idempotencyKey.raw,
            injectionSite: site,
            doseTaken: resolvedDose,
            // The pin rides only on a take (the server ignores it elsewhere).
            forceSlotInstant: status == .taken ? pin : nil
        )
        // G-1 write-ahead — this is the worst-case lost-write window: a
        // background notification action with NO UI recovery. Persist the
        // outbox entry (same idempotency key, encoded as the bulk-entry shape
        // under the `takeMedication` kind so the replay decoder routes it to
        // the same endpoint) BEFORE the send. A crash mid-send then leaves
        // exactly one replayable entry; on a 2xx the entry is removed. On a
        // retriable failure it stays durably queued and we re-throw so the
        // caller surfaces the queued state. If the write-ahead persist itself
        // failed and the send then fails retriably, `writeAhead` throws
        // `HLError.notPersisted` — honest "couldn't save", no silent loss.
        let payload = try encoder.encode(
            OutboxQueue.Payloads.ReminderIntake(entry: entry)
        )
        let op = OutboxQueue.Operation(
            id: operationID,
            kind: .takeMedication,
            payload: payload,
            idempotencyKey: idempotencyKey.raw
        )
        // F2: every surface's own write passes here (notification action,
        // Live Activity, widget, Control, Siri, alarm, the app's own mark).
        // Landed or durably queued, the dose is resolved in the shared ledger;
        // a refused write notes nothing. A landed write is noted on the slot
        // the answer names (`slotInstant`), and not at all when the answer
        // says it sits on no slot (an extra dose).
        do {
            // A tap the system cancels for its time budget stays queued,
            // never lost: the intent or action says so (`SystemBudget`).
            let receipt = try await outbox.writeAhead(op) { [self] in
                try await askAboutTakeIfNeeded(entry)
                return try await postKeepingUnexplained(entry, headerKey: idempotencyKey.raw, operationID: operationID)
            }
            let slot = receipt?.slot ?? .unstated
            noteOwnDose(entry, answered: slot, writeKey: idempotencyKey.raw, awaitsUpload: false)
            await OwnDoseWrite.announce(Self.ownDose(entry, answered: slot))
            return receipt
        } catch let err as HLError where err.shouldPersistToOutbox {
            noteOwnDose(entry, answered: .unstated, writeKey: idempotencyKey.raw, awaitsUpload: true)
            await OwnDoseWrite.announce(Self.ownDose(entry, answered: .unstated))
            throw err
        } catch let already as MedicationAlreadyTaken where entry.skipped {
            await noteTakeHeld(already, medicationId: medicationId, slotAt: scheduledFor)
            throw already
        }
    }

    /// A skip against a server that would write it over a take.
    private func askAboutTakeIfNeeded(_ entry: BulkIntakeEntry) async throws {
        guard entry.skipped, !serverKeepsTakesOverSkips, let slotAt = entry.scheduledFor else { return }
        try await requireNoTake(medicationId: entry.medicationId, slotAt: slotAt)
    }

    /// A take of a dose more than six hours ahead is an extra dose, and only
    /// the single route can say so (`extraDose: true`). Same key and same
    /// outbox operation id as the bulk write would have had, so an undo
    /// finds the row or the queued entry. The named slot stays open and no
    /// slot is noted.
    private func recordExtraDoseFromReminder(
        medicationId: String,
        takenAt: Date,
        injectionSite: InjectionSite?,
        doseTaken: String?,
        operationID: UUID,
        idempotencyKey: IdempotencyKey
    ) async throws -> ReminderIntakeReceipt? {
        let logged = try await logIntakeReturningSlot(
            medicationId: medicationId,
            scheduledFor: nil,
            takenAt: takenAt,
            skipped: false,
            doseTaken: doseTaken,
            injectionSite: injectionSite,
            extraDose: true,
            operationID: operationID,
            idempotencyKey: idempotencyKey
        )
        // An answer that says nothing (a server before 1.49.0) still wrote
        // no slot the app could name: the take went out without one.
        let slot: IntakeAnsweredSlot = logged.slot == .unstated ? .noSlot : logged.slot
        return ReminderIntakeReceipt(rowID: logged.intake.id, syncVersion: logged.intake.syncVersion, slot: slot)
    }

    /// The dose this write resolved, as every surface's ending reads it
    /// (``OwnDoseWrite``); `nil` for an extra dose.
    private static func ownDose(_ entry: BulkIntakeEntry, answered: IntakeAnsweredSlot) -> OwnDoseWrite.Dose? {
        OwnDoseWrite.dose(
            medicationId: entry.medicationId, sent: entry.scheduledFor, pin: entry.forceSlotInstant,
            answered: answered, skipped: entry.skipped
        )
    }

    private func noteOwnDose(
        _ entry: BulkIntakeEntry,
        answered: IntakeAnsweredSlot,
        writeKey: String,
        awaitsUpload: Bool
    ) {
        guard let slotAt = answered.resolved(sent: entry.forceSlotInstant ?? entry.scheduledFor) else { return }
        ownDoseLedger.record(ResolvedDose(
            medicationId: entry.medicationId,
            slotAt: slotAt,
            takenAt: entry.takenAt,
            source: "IOS",
            outcome: entry.skipped ? .skipped : .taken,
            origin: ResolvedDose.ownWriteOrigin,
            writeKey: writeKey,
            awaitsUpload: awaitsUpload ? true : nil
        ))
    }

    /// **F2 — the outbox settled a queued intake.** Landed keeps the ledger
    /// entry (the next server answer supersedes it); given up removes it, so
    /// the dose is open again. A key without an entry is a no-op.
    /// `replacedTake`: the write was to change a take into a skip.
    func settleOwnDose(writeKey: String, landed: Bool, replacedTake: Bool = false) async {
        let noted = ownDoseLedger.read().first { $0.writeKey == writeKey }
        ownDoseLedger.settleOwnWrite(writeKey: writeKey, landed: landed)
        guard let noted, !landed else { return }
        await OwnDoseWrite.onGivenUp?(
            OwnDoseWrite.Dose(medicationId: noted.medicationId, slots: [noted.slotAt], taken: noted.wasTaken), replacedTake
        )
    }

    /// Replay path for the reminder-driven intake — used by
    /// `OutboxReplayService` when the original `recordFromReminder`
    /// call hit a retriable error and the entry sat in the outbox
    /// until the next reachability tick. Idempotency-key persisted
    /// from the original attempt so server-side dedup catches retries
    /// that did in fact land before the local error surfaced.
    func replayReminderIntake(
        entry: BulkIntakeEntry,
        idempotencyKey: String,
        headerKey: String? = nil,
        operationID: UUID? = nil
    ) async throws {
        do {
            try await askAboutTakeIfNeeded(entry)
            let receipt = try await postKeepingUnexplained(entry, headerKey: headerKey ?? idempotencyKey, operationID: operationID)
            correctQueuedOwnDose(entry, answered: receipt?.slot ?? .unstated, writeKey: idempotencyKey)
        } catch let already as MedicationAlreadyTaken {
            // A skip that waited too long: the take stands, and the person
            // hears of it (``OutboxReplayService/onAlreadyTaken(_:_:)``).
            if entry.skipped {
                await noteTakeHeld(already, writeKey: idempotencyKey)
                throw already
            }
            // The slot was taken elsewhere while the write waited. Nothing is
            // left to deliver, and nothing was lost: the row is done, not a
            // non-retriable refusal that reports a discarded write.
        }
    }

    /// A queued write was noted on the slot it named. Once it lands, the
    /// answer decides: no slot (an extra dose) opens the named slot again,
    /// another slot moves the entry there. The replay service settles the
    /// entry as landed afterwards; a key without an entry is a no-op.
    private func correctQueuedOwnDose(_ entry: BulkIntakeEntry, answered: IntakeAnsweredSlot, writeKey: String) {
        let sent = entry.forceSlotInstant ?? entry.scheduledFor
        switch answered {
        case .unstated:
            return
        case .noSlot:
            ownDoseLedger.settleOwnWrite(writeKey: writeKey, landed: false)
        case let .slot(instant):
            if let sent, abs(sent.timeIntervalSince(instant)) < 1 { return }
            ownDoseLedger.settleOwnWrite(writeKey: writeKey, landed: false)
            noteOwnDose(entry, answered: answered, writeKey: writeKey, awaitsUpload: false)
        }
    }

    /// **A dose the server skipped without a known reason goes out again under
    /// a new header.**
    ///
    /// The server keeps a `200` for a day under the `Idempotency-Key` header,
    /// a skipped entry included, so the same request would get the same answer
    /// for a day. The key IN the entry stays: the server stores it on the row,
    /// it is what prevents a second dose and what an undo names. An entry
    /// without one keeps its header. The new header is on disk before anything
    /// is sent with it; a `500`, a timeout or a cancelled send keeps the old.
    private func postKeepingUnexplained(
        _ entry: BulkIntakeEntry,
        headerKey: String,
        operationID: UUID?
    ) async throws -> ReminderIntakeReceipt? {
        do {
            return try await postSettlingPin(entry, headerKey: IdempotencyKey(raw: headerKey))
        } catch where IntakeBulkVerdict.isUnexplained(error) {
            if let operationID { await outbox.renewHeaderKey(of: operationID) }
            throw error
        }
    }

    /// The entry, and what its pin meets (`+HeldSlot`).
    private func postSettlingPin(_ entry: BulkIntakeEntry, headerKey: IdempotencyKey) async throws -> ReminderIntakeReceipt? {
        guard !entry.skipped, let slot = entry.forceSlotInstant, let takenAt = entry.takenAt else {
            return try await postBulkIntakeInternal(entries: [entry], idempotencyKey: headerKey)
        }
        let take = PinnedTake(medicationId: entry.medicationId, slot: slot, takenAt: takenAt, writeKey: entry.idempotencyKey)
        return try await settlingPin(take) { row in
            ReminderIntakeReceipt(rowID: row.id, syncVersion: row.syncVersion, slot: .slot(row.scheduledFor))
        } send: { retry in
            switch retry {
            case nil: try await postBulkIntakeInternal(entries: [entry], idempotencyKey: headerKey)
            case let .pinned(header): try await postBulkIntakeInternal(entries: [entry], idempotencyKey: header)
            case let .byScheduledFor(header): try await postBulkIntakeInternal(entries: [entry.unpinned()], idempotencyKey: header)
            }
        }
    }

    /// Internal wire-call. Shared by the live and replay paths so the
    /// happy-path response handling is single-source. `actor`-isolated
    /// because the parent type is an actor — Swift 6 carries the
    /// isolation through extension methods automatically.
    private func postBulkIntakeInternal(
        entries: [BulkIntakeEntry],
        idempotencyKey: IdempotencyKey
    ) async throws -> ReminderIntakeReceipt? {
        let body = BulkIntakeBody(entries: entries)
        let req: APIRequest<BulkIntakeResponse> = try .post(
            "/api/medications/intake/bulk",
            body: body,
            idempotencyKey: idempotencyKey
        )
        let response = try await api.send(req)
        if let first = response.entries.first, let already = MedicationAlreadyTaken(entry: first) {
            throw already
        }
        if let first = response.entries.first, first.status == "skipped",
           first.reason == MedicationAlreadyTaken.pinOccupiedReason
        {
            // D3 #6: the pinned slot has an answer. Nothing was written. The
            // entry names the take that holds the slot (contract §3.3); both
            // are null when a skip holds it.
            throw IntakePinHeld(
                takenAt: first.takenAt.flatMap(IntakeAnsweredSlot.parse),
                source: first.takenVia
            )
        }
        if let first = response.entries.first, first.status == "skipped" {
            throw IntakeBulkVerdict.error(reason: first.reason)
        }
        guard let first = response.entries.first else { return nil }
        return ReminderIntakeReceipt(rowID: first.rowID, syncVersion: first.rowSyncVersion, slot: first.slot)
    }
}

private extension String {
    /// `nil` when the trimmed string is empty, otherwise the trimmed string —
    /// so an empty actual-dose field records under the configured dose rather
    /// than persisting a blank `doseTaken`.
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Wire envelope for `POST /api/medications/intake/bulk`. The route
/// accepts up to 500 entries per call; we only ever send one from the
/// notification action path. File-private — the action handler talks
/// to `recordFromReminder` not to the raw body.
private struct BulkIntakeBody: Codable {
    let entries: [MedicationsRepository.BulkIntakeEntry]
}

/// Server response shape for the bulk endpoint — we treat the outer
/// counts as informational and only act on the first entry.
///
/// **#191 (final).** The envelope stays as in 1.48:
/// `data: { processed, inserted, updated, duplicates, skipped, entries: [...] }`.
/// Each entry is `{ index, status, id }`; only `status` gains
/// `alreadyTaken`, and such an entry carries the recorded row in `intake`
/// with its `takenAt` and `takenVia` next to it. `duplicate` keeps its old
/// meaning, an idempotent replay of the same key. There is no `results`.
/// `syncVersion` is read from `intake` (and a flat one, should the server
/// add it), so an undo can name the version it saw.
private struct BulkIntakeResponse: Decodable {
    struct Row: Decodable {
        let id: String?
        let syncVersion: Int?

        private enum CodingKeys: String, CodingKey {
            case id, syncVersion
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            syncVersion = try? c.decodeIfPresent(Int.self, forKey: .syncVersion)
        }
    }

    struct Entry: Decodable {
        let index: Int?
        let status: String
        let id: String?
        let reason: String?
        let intake: Row?
        let takenAt: String?
        let takenVia: String?
        let syncVersion: Int?
        /// `slotInstant` (contract §3.2): on every entry of a 1.49.0 answer.
        let slot: IntakeAnsweredSlot

        private enum CodingKeys: String, CodingKey {
            case index, status, id, reason, intake, takenAt, takenVia, syncVersion, slotInstant
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            index = try? c.decodeIfPresent(Int.self, forKey: .index)
            status = try c.decode(String.self, forKey: .status)
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            reason = try? c.decodeIfPresent(String.self, forKey: .reason)
            intake = try? c.decodeIfPresent(Row.self, forKey: .intake)
            takenAt = try? c.decodeIfPresent(String.self, forKey: .takenAt)
            takenVia = try? c.decodeIfPresent(String.self, forKey: .takenVia)
            syncVersion = try? c.decodeIfPresent(Int.self, forKey: .syncVersion)
            slot = IntakeAnsweredSlot.decode(from: c, forKey: .slotInstant)
        }

        /// The row the entry wrote, or the first take it found.
        var rowID: String? {
            id ?? intake?.id
        }

        /// The row's version as the server last wrote it, when sent.
        var rowSyncVersion: Int? {
            intake?.syncVersion ?? syncVersion
        }
    }

    let entries: [Entry]
}

/// What a bulk take or skip from the app wrote: the row and, when the server
/// sent it, the row's `syncVersion` (#191). An undo sends both preconditions.
public struct ReminderIntakeReceipt: Sendable, Equatable {
    public let rowID: String?
    public let syncVersion: Int?
    /// The slot the answer names (`slotInstant`): the canonical slot of the
    /// row, none for an extra dose, unstated on a server before 1.49.0.
    public let slot: IntakeAnsweredSlot

    public init(rowID: String?, syncVersion: Int?, slot: IntakeAnsweredSlot = .unstated) {
        self.rowID = rowID
        self.syncVersion = syncVersion
        self.slot = slot
    }
}

/// **#189 (6) — the slot was already taken.**
///
/// Server 1.49.0 never overwrites a taken slot (#191): the single routes
/// answer 200 with `alreadyTaken: true` and the first take, and the bulk
/// route will answer the same per entry. Nothing was written, nothing is
/// queued; every take path shows "Already taken at 07:12 (pill box)" instead
/// of a success. The bulk entry says it with `status: "alreadyTaken"`.
public struct MedicationAlreadyTaken: Error, Sendable, Equatable {
    public let takenAt: Date?
    public let source: String?

    public init(takenAt: Date?, source: String?) {
        self.takenAt = takenAt
        self.source = source
    }

    static let markers: Set<String> = ["alreadytaken", "already_taken", "already-taken"]

    /// The bulk entry's skip reason for a pin onto a slot another dose holds
    /// (`force_slot_occupied`, `intake-bulk/entry-attribution.ts`).
    static let pinOccupiedReason = "force_slot_occupied"

    /// The `HLError` code the app's surfaces carry it under.
    public static let errorCode = "medications.intake.alreadyTaken"

    fileprivate init?(entry: BulkIntakeResponse.Entry) {
        let said = [entry.status, entry.reason ?? ""].map { $0.lowercased() }
        guard said.contains(where: Self.markers.contains) else { return nil }
        self.init(takenAt: entry.takenAt.flatMap(IntakeAnsweredSlot.parse), source: entry.takenVia)
    }

    /// The notice the in-app surfaces show (a 409 under ``errorCode``).
    public var notice: HLError {
        .server(status: 409, code: Self.errorCode, message: message)
    }

    /// Whether `error` is such a ``notice``.
    static func isNotice(_ error: HLError) -> Bool {
        if case .server(_, errorCode, _) = error { true } else { false }
    }

    /// "Already taken at 07:12 (Telegram)", the source left out when unknown.
    public var message: String {
        guard let takenAt else {
            return String(localized: "med.already_taken", defaultValue: "Already taken")
        }
        let time = takenAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .person))
        guard let label = Self.sourceLabel(source) else {
            return String(format: String(localized: "med.already_taken.time", defaultValue: "Already taken at %@"), time)
        }
        return String(
            format: String(localized: "med.already_taken.time_source", defaultValue: "Already taken at %1$@ (%2$@)"),
            time,
            label
        )
    }

    /// `takenVia` as the person reads it (#191, final). INTEGRATION (any
    /// API-token client) names no source; an unknown value is "another
    /// device".
    static func sourceLabel(_ raw: String?) -> String? {
        switch MedicationTakenVia(wire: raw) {
        case .web: String(localized: "med.already_taken.source.web", defaultValue: "web")
        case .app: String(localized: "med.already_taken.source.iphone", defaultValue: "iPhone")
        // An API token can stand for anything (a pill box, a script, a
        // shortcut): the source is not named, only the time.
        case .integration: nil
        case .telegram: String(localized: "med.already_taken.source.telegram", defaultValue: "Telegram")
        case .appleHealth: String(localized: "med.already_taken.source.apple_health", defaultValue: "Apple Health")
        case .importer: String(localized: "med.already_taken.source.import", defaultValue: "import")
        case .auto: String(localized: "med.already_taken.source.auto", defaultValue: "automatic")
        case .other: String(localized: "med.already_taken.source.other", defaultValue: "another device")
        case nil: nil
        }
    }
}

/// **#191 — "taken at 07:12 (pill box)" on today's rows.** Built from the
/// row's `takenAt` and `takenVia`. Only a take another device or service
/// recorded gets a note; the app's own take (`APP`) and a row without a
/// source stay as they were.
public enum MedicationTakenNote {
    public static func text(for intake: MedicationIntake) -> String? {
        guard intake.status == .taken, let takenAt = intake.takenAt,
              let via = MedicationTakenVia(wire: intake.takenVia), via != .app,
              let label = MedicationAlreadyTaken.sourceLabel(intake.takenVia) else { return nil }
        return String(
            format: String(localized: "med.today.taken_via", defaultValue: "taken at %1$@ (%2$@)"),
            takenAt.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .person)),
            label
        )
    }
}
