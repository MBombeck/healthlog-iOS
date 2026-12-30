import Foundation

/// T-3 CRUD orchestration + W-MED2 synth-placeholder mark routing —
/// moved verbatim out of `MedicationsStore.swift` so the store file
/// stays under SwiftLint's `file_length` ceiling (pure code movement,
/// no behavior change).
public extension MedicationsStore {
    // MARK: - T-3 CRUD orchestration

    /// Outcome surface for the Add/Edit sheets. Mirrors the optimistic-write
    /// contract of `mark(intake:status:)`: the store has already applied the
    /// patch to its in-memory list by the time `.success` returns; on
    /// `.queued` the network attempt landed in the outbox (retriable error)
    /// and a snackbar / banner upstream should communicate the deferred state.
    enum WriteOutcome: Sendable, Equatable {
        case success
        case queued
        case failed(HLError)

        /// `true` when the write reached the surface (optimistic patch
        /// stands — success or outbox-queued). `false` only on `.failed`,
        /// where the optimistic state was rolled back. Drives the undo-token
        /// gate: nothing landed → nothing to undo.
        var didLand: Bool {
            switch self {
            case .success, .queued: true
            case .failed: false
            }
        }
    }

    /// Create a new medication. Optimistic add to `medications` happens
    /// **after** the network response so the server-assigned `id` is the
    /// canonical key (no temp-id rewrite). On retriable failure the row
    /// is *not* prepended — the outbox will replay and the next `load()`
    /// will pull the server row in. On non-retriable failure surfaces an
    /// HLError and leaves the list untouched.
    @discardableResult
    func create(_ body: MedicationsRepository.MedicationCreate) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        do {
            let created = try await repo.create(body)
            try sessionLease.requireCurrent()
            bumpMutationGeneration() // Protect this optimistic insert
            medications.insert(created, at: 0)
            // Patch through to the SWR list-cache so the next observe on
            // `.medicationsList` sees the new row immediately instead of
            // a stale-without-it array. Mirrors `mark(intake:)` pattern.
            // Compliance-window must invalidate too — a newly-created
            // medication shifts which dose-events count towards today's
            // ring (Arch-C1 reconcile).
            if let swr {
                await swr.writeThrough(.medicationsList, value: medications)
                try sessionLease.requireCurrent()
                await swr.invalidate([
                    dashboardSummaryKey,
                    .healthScore,
                    .medicationsCompliance(days: Self.complianceDaysWindow)
                ])
                try sessionLease.requireCurrent()
            }
            reconcileSpeziSchedulerIfAvailable()
            return .success
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = err
            return err.shouldPersistToOutbox ? .queued : .failed(err)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            return .failed(wrapped)
        }
    }

    /// Apply an in-place patch. On retriable network failure the outbox
    /// queues the PUT (see `MedicationsRepository.update`) and the store
    /// keeps the **previous** value visible — the user re-attempt path is
    /// "refresh" once online (or the outbox replay drains it). On success
    /// the returned wire row replaces the local row.
    @discardableResult
    func update(id: String, patch: MedicationsRepository.MedicationPatch) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        do {
            let updated = try await repo.update(id: id, patch: patch)
            try sessionLease.requireCurrent()
            try await adoptUpdated(updated, sessionLease: sessionLease)
            return .success
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = err
            return err.shouldPersistToOutbox ? .queued : .failed(err)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            return .failed(wrapped)
        }
    }

    /// The server's row after a write takes the local one's place, and every
    /// planner reads the plan anew (reminders, alarms, Live Activity).
    internal func adoptUpdated(_ updated: Medication, sessionLease: AuthenticatedSessionLease) async throws {
        bumpMutationGeneration() // Protect this optimistic swap
        if let i = medications.firstIndex(where: { $0.id == updated.id }) {
            medications[i] = updated
        } else {
            medications.append(updated)
        }
        // Compliance-window must invalidate too — schedule / dose / unit
        // edits change which intakes count for today's ring (Arch-C1).
        if let swr {
            await swr.writeThrough(.medicationsList, value: medications)
            try sessionLease.requireCurrent()
            await swr.invalidate([
                dashboardSummaryKey,
                .healthScore,
                .medicationsCompliance(days: Self.complianceDaysWindow)
            ])
            try sessionLease.requireCurrent()
        }
        reconcileSpeziSchedulerIfAvailable()
    }

    /// Archive the medication: `active = false` on the server, which keeps
    /// the row and its history (``MedicationsRepository/archive(id:)``).
    /// Locally we apply the same patch + an `archivedAt` timestamp so the
    /// "Archived" filter renders relative-time without a refresh.
    ///
    /// On retriable failure we still apply the optimistic local patch so
    /// the user sees their archive intent reflected; the outbox replay
    /// sends it later. On non-retriable failure we restore the original row
    /// (no archive happened, surface the error).
    @discardableResult
    func archive(id: String, now: Date = .now) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        guard let originalIndex = medications.firstIndex(where: { $0.id == id }) else {
            return .failed(.unknown("Medication not found"))
        }
        let original = medications[originalIndex]
        bumpMutationGeneration() // Protect this optimistic archive patch
        let archived = archiving(original, at: now)
        medications[originalIndex] = archived
        // Compliance-window must invalidate too — archive removes the
        // medication from the active set so today's ring needs to drop
        // its dose-events (Arch-C1).
        if let swr {
            await swr.writeThrough(.medicationsList, value: medications)
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            await swr.invalidate([
                dashboardSummaryKey,
                .healthScore,
                .medicationsCompliance(days: Self.complianceDaysWindow)
            ])
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
        }
        // Spezi reconcile picks up the optimistic archive flag and
        // purges this medication's Task versions on the next save tick.
        // The roll-back below re-runs the reconcile to restore them
        // if the server delete fails non-retriably.
        reconcileSpeziSchedulerIfAvailable()
        // Queue undo BEFORE the network round-trip. The row stands as it was at
        // once. An archiving that never left the device is taken back there; one
        // the server has, or may have, is reversed by `active = true`, which
        // waits in the outbox without a connection.
        undoCoordinator?.enqueue(
            message: String(localized: "undo.medication.archived")
        ) { [weak self] in
            guard let self, sessionLease.isCurrent else { return }
            let neverSent = await repo.withdrawQueuedArchive(id: original.id)
            guard sessionLease.isCurrent else { return }
            await putBack(original, sessionLease: sessionLease)
            // One that was off before stays off: the archiving changed nothing.
            guard !neverSent, original.active, sessionLease.isCurrent else { return }
            if case .failed = await unarchive(id: original.id), sessionLease.isCurrent {
                // Refused: the server's row is the archived one.
                await putBack(archived, sessionLease: sessionLease)
            }
        }
        do {
            try await repo.archive(id: id)
            try sessionLease.requireCurrent()
            return .success
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = err
            if err.shouldPersistToOutbox {
                // Optimistic archive stays; outbox will retry (incl. a
                // transient-refresh 401 the repo durably enqueued). Leave
                // the undo affordance live — the user can still recover.
                return .queued
            }
            await putBack(original, sessionLease: sessionLease)
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            // Non-retriable failure rolled the optimistic archive back —
            // the row is back to `active=true` locally and never went
            // archive-side server-side. The undo affordance would just
            // re-fire `unarchive` on an already-active row, so drop it.
            undoCoordinator?.dismiss(reason: .cancelled)
            return .failed(err)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            if let i = medications.firstIndex(where: { $0.id == id }) {
                medications[i] = original
            }
            reconcileSpeziSchedulerIfAvailable()
            undoCoordinator?.dismiss(reason: .cancelled)
            return .failed(wrapped)
        }
    }

    /// The row as it stood before an archiving that did not happen, with the
    /// reminders the archiving had taken out of the plan.
    private func putBack(_ original: Medication, sessionLease: AuthenticatedSessionLease) async {
        bumpMutationGeneration()
        if let i = medications.firstIndex(where: { $0.id == original.id }) {
            medications[i] = original
        }
        if let swr {
            await swr.writeThrough(.medicationsList, value: medications)
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
        }
        reconcileSpeziSchedulerIfAvailable()
    }

    /// Restore an archived medication (rollback the archive intent before
    /// the server has confirmed, or undo from the Archived list). Routes
    /// through `update(id:, patch:)` with `active=true`.
    @discardableResult
    func unarchive(id: String) async -> WriteOutcome {
        await switchOn(id: id)
    }

    /// `active = true`. An archiving still waiting is taken back first: sent
    /// afterwards, it would switch the medication off again.
    private func switchOn(id: String) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        _ = await repo.withdrawQueuedArchive(id: id)
        guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
        return await update(id: id, patch: .init(active: true))
    }

    // MARK: - Build 6.2 — lifecycle (pause / reactivate / end)

    /// **Pause** the medication — flips `active` to `false` via
    /// `PUT /api/medications/[id]`. The server stamps `pausedAt = now()` and
    /// opens a durable pause era (`v1.25 H-MED1`), so paused days drop out of
    /// the compliance denominator instead of counting as missed. Distinct from
    /// ``archive(id:now:)``: pause carries no local `archivedAt` stamp and no
    /// undo toast — it is a deliberate, reversible "aussetzen", surfaced with
    /// its own `pausedAt` state rather than as a soft-delete. Reactivate via
    /// ``reactivateMedication(id:)``.
    @discardableResult
    func pauseMedication(id: String) async -> WriteOutcome {
        await update(id: id, patch: .init(active: false))
    }

    /// **Reactivate** a paused (or archived) medication — flips `active` back to
    /// `true`; the server clears `pausedAt` and closes the open pause era.
    @discardableResult
    func reactivateMedication(id: String) async -> WriteOutcome {
        await switchOn(id: id)
    }

    /// **End the course.** With `canEndCourse` on the row (server 1.46.0,
    /// #1280) the server ends it now (`POST …/courses/end`): from `endedAt` on
    /// nothing is due or reminded, so the local plan drops tonight's reminder
    /// at once. An older server keeps the 1.4 way, `PUT endsOn = today`
    /// (whole-day: the course still doses through the evening).
    @discardableResult
    func endMedication(id: String, on date: Date = .now) async -> WriteOutcome {
        guard medications.first(where: { $0.id == id })?.serverEndsCourseNow == true else {
            return await update(id: id, patch: .init(endsOn: ProfileDay.key(for: date))) // The account's day
        }
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        let result: EndMedicationCourseResult
        do {
            result = try await repo.endCourse(medicationID: id)
            try sessionLease.requireCurrent()
        } catch let HLError.server(status, _, _) where status == 409 {
            // Not running any more (ended elsewhere): nothing to end, re-read the row.
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            await load(force: true)
            return authenticatedEffectIsCurrent(sessionLease) ? .success : .failed(.canceled)
        } catch {
            // Never queued: "now" replayed later would end at another moment.
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = error as? HLError ?? .unknown(String(describing: error))
            self.error = wrapped
            return .failed(wrapped)
        }
        bumpMutationGeneration() // Protect this optimistic end
        medications = medications.map { $0.id == id ? $0.endingCourse(result, now: date) : $0 }
        reconcileSpeziSchedulerIfAvailable()
        guard let swr else { return .success }
        await swr.writeThrough(.medicationsList, value: medications)
        guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
        // The server tombstoned the placeholders from `endedAt` on.
        await swr.invalidate([
            todayIntakesKey,
            dashboardSummaryKey,
            .healthScore,
            .medicationsCompliance(days: Self.complianceDaysWindow)
        ])
        return authenticatedEffectIsCurrent(sessionLease) ? .success : .failed(.canceled)
    }

    /// **Start a new course** today (server v1.40, `POST …/courses`), offered
    /// only where the row says `canStartCourse` (never to a delegate). The
    /// answer is the course, so the list is re-read for the medication's window.
    @discardableResult
    func startCourse(id: String, on date: Date = .now) async -> WriteOutcome {
        guard medications.first(where: { $0.id == id })?.offersCourseStart == true,
              let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        do {
            try await repo.startCourse(medicationID: id, startsOn: ProfileDay.key(for: date))
            try sessionLease.requireCurrent()
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = error as? HLError ?? .unknown(String(describing: error))
            self.error = wrapped
            return .failed(wrapped)
        }
        await load(force: true)
        return authenticatedEffectIsCurrent(sessionLease) ? .success : .failed(.canceled)
    }

    /// Best-effort fetch of the saved list layout. Quietly keeps the
    /// current value on any failure (offline / older server) so
    /// the list falls back to the plain server order rather than erroring.
    func fetchListLayout() async {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return }
        await fetchListLayout(sessionLease: sessionLease)
    }

    internal func fetchListLayout(sessionLease: AuthenticatedSessionLease) async {
        if let layout = try? await repo.listLayout(), authenticatedEffectIsCurrent(sessionLease) {
            listLayout = layout
        }
    }

    // There is no list-presentation setter. `setListOrder` below is the only
    // medication-layout write the app performs, and it is order-only, so
    // whatever presentation the server has stored is never overwritten by
    // anything this app sends.

    /// Persist a new manual medication order.
    ///
    /// `order` is the full top-to-bottom id sequence the user dragged into
    /// place. It is capped at `MedicationListLayout.orderMaxEntries` (the
    /// server-side bound) before the optimistic apply + PUT so an over-long
    /// list can never be sent. Optimistic apply + Outbox + Idempotency-Key, and
    /// only `order` is on the wire — so whatever presentation the server has
    /// stored for this account is preserved rather than overwritten, which is
    /// what keeps a legacy value from being rewritten by an order change.
    ///
    /// **This is the only medication-layout write the app performs.**
    @discardableResult
    func setListOrder(_ order: [String]) async -> WriteOutcome {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return .failed(.canceled) }
        let capped = Array(order.prefix(MedicationListLayout.orderMaxEntries))
        let previous = listLayout
        guard capped != previous.order else { return .success }
        listLayout = MedicationListLayout(
            version: previous.version,
            view: previous.view,
            order: capped
        )
        do {
            let resolved = try await repo.updateListLayout(.init(order: capped))
            try sessionLease.requireCurrent()
            listLayout = resolved
            return .success
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            error = err
            if err.shouldPersistToOutbox {
                return .queued
            }
            listLayout = previous
            return .failed(err)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            listLayout = previous
            return .failed(wrapped)
        }
    }

    private func archiving(_ medication: Medication, at timestamp: Date) -> Medication {
        Medication(
            id: medication.id,
            name: medication.name,
            dose: medication.dose,
            treatmentClass: medication.treatmentClass,
            category: medication.category,
            dosesPerUnit: medication.dosesPerUnit,
            schedule: medication.schedule,
            lastTakenAt: medication.lastTakenAt,
            todayEventCount: medication.todayEventCount,
            notificationsEnabled: medication.notificationsEnabled,
            active: false,
            archivedAt: timestamp,
            // v1.39.1 — an archived record stays a record until the server says otherwise.
            trackIntake: medication.trackIntake,
            recordedSchedule: medication.recordedSchedule
        ).carryingCategoryLabel(medication.categoryLabel)
    }

    /// Void-returning mark entry point for the Today-section swipe-actions.
    ///
    /// This is now a thin delegate to the canonical
    /// `markIntakeQuick`, the single source of truth for the optimistic
    /// patch + rollback + `takenAt = min(scheduledAt, now)` clamp (the b198
    /// phantom-dose fix) + synth-id routing.
    /// The only difference vs. `markIntakeQuick` is that this surface
    /// discards the `WriteOutcome` (the swipe-action UI has no `.queued`
    /// vs. `.failed` branch to drive); `markIntakeQuick` is
    /// `@discardableResult` so the call needs no `_ =`.
    func mark(intake id: String, status: IntakeStatus) async {
        await markIntakeQuick(intakeId: id, status: status)
    }

    // MARK: - W-MED2 synth-placeholder mark routing

    /// Synth-placeholder mark for the quick-mark surface — the single
    /// synth-id mark path (W-DEDUP-INTAKE retired the Void twin). The
    /// placeholder lives in `derivedTodayIntakes` only; we append an
    /// optimistic flipped-status row into `todayIntakes` itself so the
    /// `derivedTodayIntakes` merge keeps the placeholder suppressed by
    /// id-collision while the network attempt is in-flight. On success we
    /// invalidate the today-intakes cache key so the next observe pulls the
    /// real server-created row (the dedup window suppresses our synth
    /// shadow). Mirrors `markIntakeQuick`'s `.success` / `.queued` /
    /// `.failed` discrimination so the parent can drive the offline toast or
    /// the inline error banner.
    internal func markSynthesizedPlaceholderWithOutcome(
        intakeId: String,
        status: IntakeStatus,
        now: Date,
        injectionSite: InjectionSite? = nil
    ) async -> WriteOutcome {
        await markSynthesizedPlaceholderReturningReceipt(
            intakeId: intakeId,
            status: status,
            now: now,
            injectionSite: injectionSite
        ).outcome
    }

    /// The undo-aware variant also returns the exact server event id on a
    /// completed send, or the exact durable operation id when the send queued.
    internal func markSynthesizedPlaceholderReturningReceipt(
        intakeId: String,
        status: IntakeStatus,
        now: Date,
        injectionSite: InjectionSite? = nil
    ) async -> SynthesizedMarkReceipt {
        guard let sessionLease = captureAuthenticatedSessionLease() else {
            return SynthesizedMarkReceipt(outcome: .failed(.canceled), serverEventID: nil, queuedOperationID: nil)
        }
        guard let parsed = Self.parseSynthesizedPlaceholderID(intakeId) else {
            // Malformed synth id — treat as no-op rather than spurious
            // failure (UI sometimes invokes mark for a row that was
            // already replaced by a fresh server fetch between render
            // + tap).
            return SynthesizedMarkReceipt(outcome: .success, serverEventID: nil, queuedOperationID: nil)
        }
        // A rapid second tap makes no second CREATE: it is the first one's
        // outcome. Another choice waits for it (``claimMark(_:status:)``).
        if case let .settled(outcome) = await claimMark(intakeId, status: status) {
            return SynthesizedMarkReceipt(outcome: outcome, serverEventID: nil, queuedOperationID: nil)
        }
        let receipt = await writeSynthesizedPlaceholder(
            intakeId: intakeId, parsed: parsed, status: status, now: now, injectionSite: injectionSite, sessionLease: sessionLease
        )
        endMark(intakeId, outcome: receipt.outcome)
        return receipt
    }

    private func writeSynthesizedPlaceholder(
        intakeId: String,
        parsed: (medicationId: String, scheduledAt: Date),
        status: IntakeStatus,
        now: Date,
        injectionSite: InjectionSite?,
        sessionLease: AuthenticatedSessionLease
    ) async -> SynthesizedMarkReceipt {
        guard authenticatedEffectIsCurrent(sessionLease) else {
            return SynthesizedMarkReceipt(outcome: .failed(.canceled), serverEventID: nil, queuedOperationID: nil)
        }
        // bughunt #14: the tap's moment, or on an older server the slot.
        let resolvedTakenAt = status == .taken ? takeInstant(slot: parsed.scheduledAt, now: now) : nil
        let optimistic = MedicationIntake(
            id: intakeId,
            medicationId: parsed.medicationId,
            scheduledAt: parsed.scheduledAt,
            takenAt: resolvedTakenAt,
            status: status,
            snoozedUntil: nil
        )
        appendOrReplaceOptimisticSynth(intake: optimistic)
        let operationID = UUID()
        let idempotencyKey = IdempotencyKey()
        do {
            let written = try await repo.recordFromReminderReturningReceipt(
                medicationId: parsed.medicationId,
                scheduledFor: parsed.scheduledAt,
                status: status,
                takenAt: resolvedTakenAt ?? now,
                injectionSite: injectionSite,
                operationID: operationID,
                idempotencyKey: idempotencyKey
            )
            try sessionLease.requireCurrent()
            await invalidateAfterSynthMark(sessionLease: sessionLease)
            try sessionLease.requireCurrent()
            // Re-fetch the server-canonical snapshot
            // for the affected medication on the synth-mark path too.
            // PRN / weekly meds (Trulicity) take this branch since they
            // have no today-intake row before the operator marks one.
            let affectedMedicationID = parsed.medicationId
            noteAnsweredSlot(written?.slot, medicationId: affectedMedicationID)
            refreshResolvedSlotsAfterWrite(medicationId: affectedMedicationID) // D3 #4: maybe another day's slot
            scheduleComplianceRefresh(for: affectedMedicationID, sessionLease: sessionLease)
            let mark = Self.ownMark(optimistic, status: status, takenAt: resolvedTakenAt, writeKey: idempotencyKey.raw)
                .map { $0.answered(written?.rowID, written?.syncVersion) }
            return SynthesizedMarkReceipt(outcome: .success, serverEventID: written?.rowID, queuedOperationID: nil, mark: mark)
        } catch let already as MedicationAlreadyTaken {
            // #189 (6): the slot was taken elsewhere. Nothing was written and
            // nothing may be undone; the reload shows the first take.
            let notice = already.notice
            guard authenticatedEffectIsCurrent(sessionLease) else {
                return SynthesizedMarkReceipt(outcome: .failed(.canceled), serverEventID: nil, queuedOperationID: nil)
            }
            removeOptimisticSynth(id: intakeId)
            error = notice
            await invalidateAfterSynthMark(sessionLease: sessionLease)
            return SynthesizedMarkReceipt(outcome: .failed(notice), serverEventID: nil, queuedOperationID: nil)
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else {
                return SynthesizedMarkReceipt(outcome: .failed(.canceled), serverEventID: nil, queuedOperationID: nil)
            }
            error = err
            if err.shouldPersistToOutbox {
                // Outbox replays (incl. `.unauthorized` token-expiry, WW/F1) —
                // keep the optimistic patch visible.
                // The queued row carries this key once it lands, so a take
                // noted for undo (R1 (1)) can find exactly that row.
                return SynthesizedMarkReceipt(
                    outcome: .queued, serverEventID: nil, queuedOperationID: operationID,
                    mark: Self.ownMark(optimistic, status: status, takenAt: resolvedTakenAt, writeKey: idempotencyKey.raw)
                )
            }
            removeOptimisticSynth(id: intakeId)
            return SynthesizedMarkReceipt(outcome: .failed(err), serverEventID: nil, queuedOperationID: nil)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else {
                return SynthesizedMarkReceipt(outcome: .failed(.canceled), serverEventID: nil, queuedOperationID: nil)
            }
            let wrapped = HLError.unknown(String(describing: error))
            self.error = wrapped
            removeOptimisticSynth(id: intakeId)
            return SynthesizedMarkReceipt(
                outcome: .failed(wrapped),
                serverEventID: nil,
                queuedOperationID: nil
            )
        }
    }

    /// Append the synth-marked row to `todayIntakes` (or replace an
    /// existing entry under the same synth id if the user toggles
    /// status). The `derivedTodayIntakes` merge dedups against this on
    /// every render so the original placeholder is suppressed by its
    /// own optimistic shadow.
    ///
    /// Fires `onIntakesDidChange` so the App-Badge
    /// recomputes the moment the optimistic synth row lands.
    private func appendOrReplaceOptimisticSynth(intake: MedicationIntake) {
        // Bump so an in-flight revalidation can't drop this
        // optimistic synth row (which would re-surface the placeholder + climb
        // the badge back up).
        bumpMutationGeneration()
        if let idx = todayIntakes.firstIndex(where: { $0.id == intake.id }) {
            todayIntakes[idx] = intake
        } else {
            todayIntakes.append(intake)
        }
        // No cache invalidate here (PRN / weekly meds
        // take this path): the last server snapshot keeps painting until the
        // post-mark `refreshCardComplianceSnapshot` lands the canonical value.
        onIntakesDidChange?()
    }

    /// Roll-back for non-retriable failures — drop the optimistic row so
    /// the original synth placeholder re-surfaces in
    /// `derivedTodayIntakes`.
    ///
    /// Fires `onIntakesDidChange` so the App-Badge
    /// catches up to the rollback.
    internal func removeOptimisticSynth(id: String) {
        bumpMutationGeneration() // Protect this optimistic rollback removal
        todayIntakes.removeAll { $0.id == id }
        onIntakesDidChange?()
    }

    /// Refresh + sibling-invalidate after a successful synth mark. The
    /// today-intakes key is invalidated (not writeThrough'd) so the
    /// next observe pulls the real server-created intake row and the
    /// dedup window suppresses the synth shadow. Sibling keys mirror
    /// `mark(intake:status:)`'s contract.
    internal func invalidateAfterSynthMark() async {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return }
        await invalidateAfterSynthMark(sessionLease: sessionLease)
    }

    internal func invalidateAfterSynthMark(sessionLease: AuthenticatedSessionLease) async {
        guard let swr else { return }
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        await swr.invalidate([
            todayIntakesKey,
            // The medication row carries `lastTakenAt`; a
            // synthesised-slot mark is an intake write like any other.
            .medicationsList,
            .medicationsCompliance(days: Self.complianceDaysWindow),
            dashboardSummaryKey,
            .healthScore
        ])
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
    }
}
