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
        /// See ``IntakeMarkUndo/mark``.
        var mark: UnansweredIntake?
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
        if case let .failed(reason) = receipt.outcome { await explainIfChangedSinceSeen(reason) }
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
        let resolvedTakenAt = Self.quickMarkTakenAt(original: original, status: status, now: now, capabilities: contract.capabilityDefaults)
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
        let namedSlot = await slotToWriteBy(original, status: status, replacesTake: replacesTake)
        let mark = ownMark(original, status: status, takenAt: resolvedTakenAt, writeKey: writeKey.raw, bySlot: namedSlot != nil)
        do {
            let saved = if let namedSlot {
                try await recordBySlot(namedSlot, original, status, takenAt: resolvedTakenAt, site: injectionSite, writeKey: writeKey)
            } else {
                try await repo.record(
                    intake: intakeId, status: status, takenAt: resolvedTakenAt, injectionSite: injectionSite, replacesTake: replacesTake,
                    seen: SeenIntake(original), dose: .init(medicationId: original.medicationId, slotAt: original.slotAt),
                    idempotencyKey: writeKey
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
            return RealIntakeMarkReceipt(outcome: .success, writeKey: writeKey.raw, mark: mark?.answered(saved.id, saved.syncVersion))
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
                // Keep the patch: the outbox replays.
                return RealIntakeMarkReceipt(outcome: .queued, writeKey: writeKey.raw, mark: mark)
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

    /// The slot a mark goes out under instead of its row: an open dose's skip
    /// (``slotOfGuardedSkip(_:)``), and a take tapped while an undo of the dose
    /// still waits, because that undo deletes the row.
    private func slotToWriteBy(_ row: MedicationIntake, status: IntakeStatus, replacesTake: Bool) async -> Date? {
        switch status {
        case .skipped where !replacesTake: slotOfGuardedSkip(row)
        case .taken where await repo.undoWaits(medicationId: row.medicationId, slotAt: row.slotAt, rowId: row.id): row.slotAt
        default: nil
        }
    }

    /// A mark on a real row. By its slot the key is on the row on every
    /// server, by the row itself since 1.51.
    private func ownMark(
        _ row: MedicationIntake,
        status: IntakeStatus,
        takenAt: Date,
        writeKey: String,
        bySlot: Bool
    ) -> UnansweredIntake? {
        let keyIsOnRow = bySlot || MedicationCapabilities.isOpen(.statusAlreadyTaken, defaults: contract.capabilityDefaults)
        return Self.ownMark(row, status: status, takenAt: takenAt, writeKey: writeKey, keyIsOnRow: keyIsOnRow)
    }

    /// What an undo has to prove of a mark; `nil` for a snooze, which records
    /// no dose.
    nonisolated static func ownMark(
        _ row: MedicationIntake,
        status: IntakeStatus,
        takenAt: Date?,
        writeKey: String,
        keyIsOnRow: Bool = true
    ) -> UnansweredIntake? {
        guard status == .taken || status == .skipped else { return nil }
        return UnansweredIntake(
            medicationId: row.medicationId, writeKey: writeKey, rowId: row.isSynthesizedPlaceholder ? nil : row.id, slotAt: row.slotAt,
            takenAt: status == .taken ? takenAt : nil, skipped: status == .skipped, keyIsOnRow: keyIsOnRow
        )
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
    /// sign-out). The refreshes of several marks run one after the other:
    /// cancelling the prior one lost the figure of another medication, and of
    /// the same one too, because the cancelled fetch still held its claim
    /// (`inFlightComplianceFetchIDs`) when the new one came.
    func scheduleComplianceRefresh(for medicationID: String, sessionLease: AuthenticatedSessionLease) {
        let prior = complianceRefreshTask
        complianceRefreshTask = _Concurrency.Task { @MainActor [weak self] in
            await prior?.value
            await self?.refreshCardComplianceSnapshot(for: medicationID, sessionLease: sessionLease)
        }
    }

    /// Whether the undo of a real row's mark writes the prior status again.
    /// Only `taken`, `skipped` and `snoozed` are writes the server accepts;
    /// an open (or missed) row is restored by taking the mark back.
    nonisolated static func markUndoRePosts(_ prior: IntakeStatus) -> Bool {
        prior == .taken || prior == .skipped || prior == .snoozed
    }

    /// **The undo of a take or skip on a row of the list**, from the card, the
    /// batch, the wrist or any other surface. The row shows `shown` at once.
    /// The server goes back only where the row is what this tap wrote
    /// (``MedicationsRepository/undo(_:)``): to an open dose by a delete, to
    /// anything it said before by an edit.
    func undoOwnMark(_ mark: UnansweredIntake, shown: MedicationIntake, sessionLease: AuthenticatedSessionLease) async {
        contract.undoingWriteKeys.insert(mark.writeKey)
        defer { contract.undoingWriteKeys.remove(mark.writeKey) }
        // The mark and its undo both moved the row's version on.
        let shown = mark.before == nil ? shown : shown.withoutVersion
        // One write per dose at a time, like a mark.
        if mark.before != nil, case .settled = await claimMark(shown.id, status: shown.status) { return }
        let outcome = await sendUndo(mark, shown: shown, sessionLease: sessionLease)
        if mark.before != nil { endMark(shown.id, outcome: outcome) }
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        await finishReopenedRow(shown, outcome: outcome, writeKey: mark.writeKey, sessionLease: sessionLease)
        // Refresh only: the server's card snapshot.
        await refreshCardComplianceSnapshot(for: shown.medicationId, sessionLease: sessionLease)
    }

    private func sendUndo(
        _ mark: UnansweredIntake,
        shown: MedicationIntake,
        sessionLease: AuthenticatedSessionLease
    ) async -> WriteOutcome {
        let rowID = mark.rowId ?? shown.id
        let marked = todayIntakes.first { $0.id == rowID }
        replaceTodayRow(id: rowID, with: shown)
        var outcome = WriteOutcome.queued
        do {
            let undone = try await repo.undo(mark)
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            if undone == .done { outcome = .success }
            if mark.before != nil {
                forgetOwnWrite(mark.writeKey)
                await showAgain(shown, sessionLease: sessionLease)
            }
        } catch let err as HLError where err.shouldPersistToOutbox {
            // The undo waits in the outbox; the row is back meanwhile.
        } catch {
            guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
            let reason = error as? HLError ?? .unknown(String(describing: error))
            if let marked { replaceTodayRow(id: shown.id, with: marked) }
            self.error = reason
            await explainIfChangedSinceSeen(reason)
            return .failed(reason)
        }
        guard authenticatedEffectIsCurrent(sessionLease) else { return .failed(.canceled) }
        error = nil
        // Its new version, and its new id where the server moved it back.
        if mark.before != nil, outcome == .success { readTodayAfterDelete() }
        return outcome
    }

    /// The undo of a "later": the snooze gets the end it had, or one that is
    /// over. The dose itself was not touched.
    func endSnooze(back before: MedicationIntake, token: IntakeMarkUndo, sessionLease: AuthenticatedSessionLease) async {
        guard case .claimed = await claimMark(before.id, status: before.status) else { return }
        replaceTodayRow(id: before.id, with: before)
        var outcome = WriteOutcome.queued
        let neverSent = if let key = token.ownWriteKey {
            await repo.withdrawQueuedTake(idempotencyKey: key) == .withdrawn(mayHaveLanded: false)
        } else { false }
        if !neverSent {
            let until = before.snoozedUntil.flatMap { before.status == .snoozed && $0 > .now ? $0 : nil }
            do {
                _ = try await repo.record(
                    intake: before.id, status: .snoozed, dose: .init(medicationId: before.medicationId, slotAt: before.slotAt),
                    snoozedUntil: until ?? .now
                )
                outcome = .success
            } catch let err as HLError where err.shouldPersistToOutbox {
                // Waits in the outbox.
            } catch {
                outcome = .failed(error as? HLError ?? .unknown(String(describing: error)))
            }
        }
        endMark(before.id, outcome: outcome)
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        if case let .failed(reason) = outcome { error = reason } else { error = nil }
        if outcome == .success { readTodayAfterDelete() }
    }

    /// `event` with the amount and the injection site the server has, read
    /// before the entry is deleted. Asked only for a medication whose sites are
    /// tracked and whose entry came without one.
    func completedForUndo(_ event: PaginatedIntakeEvent, known: PaginatedIntakeEvent?, medicationId: String) async -> PaginatedIntakeEvent {
        if let known, known.injectionSite != nil { return known }
        guard event.takenAt != nil, event.injectionSite == nil, undoCoordinator != nil,
              medications.first(where: { $0.id == medicationId })?.trackInjectionSites == true else { return event }
        return await (try? repo.intakeEvent(id: event.id, medicationId: medicationId)) ?? event
    }

    /// Shows a row as it was, and notes its own write in the shared ledger
    /// again while that still waits: the mark that is taken back had replaced
    /// the note.
    func showAgain(_ before: MedicationIntake, sessionLease: AuthenticatedSessionLease) async {
        let waiting = await repo.waitingMark(of: before)
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        if todayIntakes.contains(where: { $0.id == before.id }) {
            replaceTodayRow(id: before.id, with: before)
        } else {
            bumpMutationGeneration()
            todayIntakes.append(before)
            onIntakesDidChange?()
        }
        guard let waiting else { return }
        noteOwnMark(
            before, status: before.status, takenAt: before.takenAt ?? before.scheduledAt, writeKey: waiting.writeKey, awaitsUpload: true
        )
    }

    func replaceTodayRow(id: String, with row: MedicationIntake) {
        guard let idx = todayIntakes.firstIndex(where: { $0.id == id }) else { return }
        bumpMutationGeneration() // Protect the optimistic revert
        todayIntakes[idx] = row
        onIntakesDidChange?()
    }
}
