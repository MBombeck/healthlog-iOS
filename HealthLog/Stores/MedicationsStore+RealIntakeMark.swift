import Foundation

// The quick mark of a real (server) intake row, split out of
// `markIntakeQuick` so the undo can learn what the mark wrote: the key it
// went out under and the row the server answered with (bughunt #1).

extension MedicationsStore {
    /// What a quick mark of a real row wrote. `writeKey` is set whenever a
    /// write left (or was queued); a coalesced tap or a row a refresh dropped
    /// wrote nothing and carries none.
    struct RealIntakeMarkReceipt {
        let outcome: WriteOutcome
        var writeKey: String?
        /// The server's answer to a landed mark.
        var saved: MedicationIntake?
        /// The row carries `writeKey` (a write by the slot, not by the row).
        var keyIsOnRow = false
    }

    /// #366 — whether a skip or "later" may change a take.
    enum OverTake {
        /// When the row shows one: the person sees what they change.
        case asShown
        /// Always: the undo puts back what was there before the take.
        case always
        /// Never: the tap is older than the row (the wrist).
        case never
    }

    /// The real-row part of ``markIntakeQuick(intakeId:status:now:injectionSite:)``.
    func markRealIntake(
        intakeId: String,
        status: IntakeStatus,
        now: Date = .now,
        injectionSite: InjectionSite? = nil,
        overTake: OverTake = .asShown
    ) async -> RealIntakeMarkReceipt {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return RealIntakeMarkReceipt(outcome: .failed(.canceled)) }
        // A rapid second tap on the same real intake is the first one's
        // outcome; another choice waits for it (``claimMark(_:status:)``).
        if case let .settled(outcome) = await claimMark(intakeId, status: status) { return RealIntakeMarkReceipt(outcome: outcome) }
        let receipt = await writeRealIntake(
            intakeId: intakeId, status: status, now: now, injectionSite: injectionSite,
            overTake: overTake, sessionLease: sessionLease
        )
        endMark(intakeId, outcome: receipt.outcome)
        return receipt
    }

    private func writeRealIntake(
        intakeId: String,
        status: IntakeStatus,
        now: Date,
        injectionSite: InjectionSite?,
        overTake: OverTake,
        sessionLease: AuthenticatedSessionLease
    ) async -> RealIntakeMarkReceipt {
        guard authenticatedEffectIsCurrent(sessionLease) else { return RealIntakeMarkReceipt(outcome: .failed(.canceled)) }
        guard let originalIndex = todayIntakes.firstIndex(where: { $0.id == intakeId }) else {
            // Concurrent refresh dropped the row — soft no-op rather than
            // spurious `.failed`.
            return RealIntakeMarkReceipt(outcome: .success)
        }
        let original = todayIntakes[originalIndex]
        let replacesTake = overTake == .always || (overTake == .asShown && original.status == .taken)
        if status != .taken, !replacesTake, let refused = refusedLateMark(original, status: status) { return refused }
        // MEDS-RETROLOG-QUICK (b197) and bughunt #14: a past open slot
        // tapped as taken records the tap's moment where the server keeps a
        // late take on its slot (1.49.0), its slot on an older server, which
        // would re-attribute the take by band and mint an ad-hoc row.
        let resolvedTakenAt = Self.quickMarkTakenAt(
            original: original, status: status, now: now, capabilities: contract.capabilityDefaults
        )
        bumpMutationGeneration() // Protect this optimistic patch (mark)
        todayIntakes[originalIndex] = Self.optimisticMarkRow(original, status: status, takenAt: resolvedTakenAt)
        // Let the App-Badge follow the optimistic patch
        // so the icon ticks down immediately on Genommen tap, even
        // before the server roundtrip lands.
        onIntakesDidChange?()
        // Keep the last server snapshot painting through
        // the optimistic window; the post-mark refresh overwrites it with the
        // canonical value (server is the only painted source).

        let writeKey = IdempotencyKey()
        let skippedSlot = status == .skipped && !replacesTake ? slotOfGuardedSkip(original) : nil
        do {
            let saved = if let skippedSlot {
                try await recordSkip(of: original, slotAt: skippedSlot, writeKey: writeKey)
            } else {
                try await repo.record(
                    intake: intakeId, status: status, takenAt: resolvedTakenAt, injectionSite: injectionSite,
                    replacesTake: replacesTake, idempotencyKey: writeKey
                )
            }
            try sessionLease.requireCurrent()
            noteOwnMark(original, status: status, takenAt: resolvedTakenAt, writeKey: writeKey.raw, awaitsUpload: false)
            if let idx = todayIntakes.firstIndex(where: { $0.id == intakeId }) {
                todayIntakes[idx] = saved
            }
            if let swr {
                await writeTodayThrough(swr)
                try sessionLease.requireCurrent()
                await swr.invalidate(intakeSiblingKeys)
                try sessionLease.requireCurrent()
            }
            onIntakesDidChange?()
            // Re-fetch the server-canonical card
            // snapshot for the affected medication so the bar moves
            // to the new percentage as soon as the round-trip lands.
            // Detached so the success return isn't blocked on the
            // compliance round-trip.
            scheduleComplianceRefresh(for: original.medicationId, sessionLease: sessionLease)
            return RealIntakeMarkReceipt(outcome: .success, writeKey: writeKey.raw, saved: saved, keyIsOnRow: skippedSlot != nil)
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return RealIntakeMarkReceipt(outcome: .failed(.canceled)) }
            error = err
            // WC/D1 + WW/F1: the repo enqueues to the Outbox for everything
            // `shouldPersistToOutbox` covers (retriable network/5xx PLUS
            // `.unauthorized` token-expiry). Keep the optimistic patch + report
            // `.queued` for ALL of those — gating on `isRetriable` here would
            // roll back + report `.failed` for a 401 the repo just durably
            // queued (the watch-mood-vanishes class of bug).
            if err.shouldPersistToOutbox {
                // F2: the queued take survives a reload and a relaunch.
                noteOwnMark(original, status: status, takenAt: resolvedTakenAt, writeKey: writeKey.raw, awaitsUpload: true)
                // Once more, now that the dose is known to wait: the watch
                // must be able to open it again (``WatchSnapshot/resolving(_:)``).
                onIntakesDidChange?()
                return RealIntakeMarkReceipt(outcome: .queued, writeKey: writeKey.raw) // keep patch — outbox replays
            }
            if let idx = todayIntakes.firstIndex(where: { $0.id == intakeId }) {
                todayIntakes[idx] = original
            }
            // Rollback also re-publishes the badge — the dose returns
            // to pending and the count climbs back to its pre-mark value.
            onIntakesDidChange?()
            return RealIntakeMarkReceipt(outcome: .failed(err))
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return RealIntakeMarkReceipt(outcome: .failed(.canceled)) }
            // #191: the slot already held a take; nothing was written. The
            // notice says when; the next load shows the first take.
            let already = error as? MedicationAlreadyTaken
            let wrapped = already?.notice ?? HLError.unknown(String(describing: error))
            self.error = wrapped
            // 1.7 (R1 #8): an already-taken slot stays taken, not reopened.
            settleRefusedMark(intakeId: intakeId, original: original, already: already)
            return RealIntakeMarkReceipt(outcome: .failed(wrapped))
        }
    }
}

extension MedicationsStore {
    /// #366 — a skip or "later" on a row that is only behind the take
    /// this phone knows of never goes out: the row shows the take instead.
    private func refusedLateMark(_ original: MedicationIntake, status: IntakeStatus) -> RealIntakeMarkReceipt? {
        guard let take = knownTake(of: original, isSkip: status == .skipped) else { return nil }
        settleRefusedMark(intakeId: original.id, original: original, already: take)
        error = take.notice
        return RealIntakeMarkReceipt(outcome: .failed(take.notice))
    }

    /// `takenAt` of a quick mark on a real row: the moment of the tap, or
    /// for a past open slot on an older server its slot
    /// (``MedicationTakeInstant``, bughunt #14).
    nonisolated static func quickMarkTakenAt(
        original: MedicationIntake,
        status: IntakeStatus,
        now: Date,
        capabilities: UserDefaults?
    ) -> Date {
        guard status == .taken, original.status == .pending else { return now }
        return MedicationTakeInstant.takenAt(slot: original.scheduledAt, now: now, defaults: capabilities)
    }

    /// The row a quick mark paints before the server answers.
    nonisolated static func optimisticMarkRow(_ original: MedicationIntake, status: IntakeStatus, takenAt: Date) -> MedicationIntake {
        MedicationIntake(
            id: original.id,
            medicationId: original.medicationId,
            scheduledAt: original.scheduledAt,
            takenAt: status == .taken ? takenAt : original.takenAt,
            status: status,
            snoozedUntil: nil
        )
    }

    /// `takenAt` of a take on `slot` against this store's server
    /// (``MedicationTakeInstant``, bughunt #14).
    func takeInstant(slot: Date, now: Date) -> Date {
        MedicationTakeInstant.takenAt(slot: slot, now: now, defaults: contract.capabilityDefaults)
    }

    /// Senior M3 — keep a handle so `clearOnLogout()` can cancel an
    /// in-flight refresh (stale-compliance PHI flash on shared-device
    /// sign-out). Replace (cancel) any prior in-flight refresh so only the
    /// latest mark's snapshot fetch stays live.
    func scheduleComplianceRefresh(for medicationID: String, sessionLease: AuthenticatedSessionLease) {
        complianceRefreshTask?.cancel()
        complianceRefreshTask = _Concurrency.Task { @MainActor [weak self] in
            await self?.refreshCardComplianceSnapshot(for: medicationID, sessionLease: sessionLease)
        }
    }

    /// Whether the undo of a real row's mark writes the prior status again.
    /// Only `taken`, `skipped` and `snoozed` are writes the server accepts;
    /// an open (or missed) row is restored by taking the mark back.
    nonisolated static func markUndoRePosts(_ prior: IntakeStatus) -> Bool {
        prior == .taken || prior == .skipped || prior == .snoozed
    }

    /// **bughunt #1 — undo of a take or skip on an open real row.** The
    /// mark is withdrawn while it still waits in the outbox; otherwise the
    /// row it wrote is deleted, which opens the slot again (the route the
    /// undo of an external take uses). The precondition is the row's
    /// `syncVersion` from the write's answer: the server keeps no key on a
    /// row it updated in place, except for a skip written by its slot. A refusal puts the mark back on screen.
    func undoMarkOnOpenRow(
        _ snapshot: MedicationIntake,
        token: IntakeMarkUndo,
        sessionLease: AuthenticatedSessionLease
    ) async {
        await takeBackMarkOnOpenRow(snapshot, token: token, sessionLease: sessionLease)
        // Refresh only, like the synth branch: the server's card snapshot.
        await refreshCardComplianceSnapshot(for: snapshot.medicationId, sessionLease: sessionLease)
    }

    private func takeBackMarkOnOpenRow(
        _ snapshot: MedicationIntake,
        token: IntakeMarkUndo,
        sessionLease: AuthenticatedSessionLease
    ) async {
        let rowID = token.serverRowID ?? snapshot.id
        let marked = todayIntakes.first { $0.id == rowID }
        replaceTodayRow(id: rowID, with: snapshot)
        if let key = token.ownWriteKey,
           case .withdrawn = await repo.withdrawQueuedTake(idempotencyKey: key)
        {
            // Never left the device: the server has nothing to take back.
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            await finishReopenedRow(snapshot, outcome: .queued, writeKey: key, sessionLease: sessionLease)
            error = nil
            return
        }
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        do {
            try await repo.deleteIntake(
                medicationId: snapshot.medicationId,
                eventId: rowID,
                expected: undoPrecondition(syncVersion: token.syncVersion, idempotencyKey: token.idempotencyKey)
            )
            try sessionLease.requireCurrent()
            await finishReopenedRow(snapshot, outcome: .success, writeKey: token.ownWriteKey, sessionLease: sessionLease)
            error = nil
        } catch let err as HLError where err.shouldPersistToOutbox {
            // The delete waits in the outbox; the slot is open meanwhile.
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            await finishReopenedRow(snapshot, outcome: .queued, writeKey: token.ownWriteKey, sessionLease: sessionLease)
        } catch let err as HLError {
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            if let marked { replaceTodayRow(id: snapshot.id, with: marked) }
            error = err
            await explainIfChangedSinceSeen(err)
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            if let marked { replaceTodayRow(id: snapshot.id, with: marked) }
            self.error = .unknown(String(describing: error))
        }
    }

    private func replaceTodayRow(id: String, with row: MedicationIntake) {
        guard let idx = todayIntakes.firstIndex(where: { $0.id == id }) else { return }
        bumpMutationGeneration() // Protect the optimistic revert
        todayIntakes[idx] = row
        onIntakesDidChange?()
    }
}

extension MedicationsRepository {
    /// Withdraws a quick mark (`takeMedication`) that has not left the
    /// device, found by the key it was queued under. A mark that may already
    /// be on the server is left alone (`.goingOut`).
    func withdrawQueuedTake(idempotencyKey: String) async -> OutboxQueue.PendingWithdrawal {
        await outbox.withdrawPending(acceptingMaybeLanded: false) { op in
            op.kind == .takeMedication && op.idempotencyKey == idempotencyKey
        }
    }
}
