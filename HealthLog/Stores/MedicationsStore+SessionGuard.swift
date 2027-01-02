import Foundation

extension MedicationsStore {
    /// Replaces the anonymous test boundary with AppContainer's shared account
    /// generation. Binding is single-shot so a store can never drift between
    /// two registries while work is in flight.
    func bindAuthenticatedSessionRegistry(
        _ registry: AuthenticatedSessionLeaseRegistry,
        ownerIDProvider: @escaping @Sendable () -> String?
    ) {
        precondition(ownsAuthenticatedSessionRegistry, "authenticated registry already bound")
        authenticatedSessionRegistry.invalidate()
        authenticatedSessionRegistry = registry
        authenticatedSessionOwnerProvider = ownerIDProvider
        ownsAuthenticatedSessionRegistry = false
    }

    /// Captures immutable account identity once, before an authenticated
    /// operation reaches its first suspension.
    func captureAuthenticatedSessionLease() -> AuthenticatedSessionLease? {
        guard let ownerID = authenticatedSessionOwnerProvider()?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !ownerID.isEmpty else
        {
            return nil
        }
        return authenticatedSessionRegistry.capture(ownerID: ownerID)
    }

    func authenticatedEffectIsCurrent(_ sessionLease: AuthenticatedSessionLease?) -> Bool {
        sessionLease?.isCurrent == true
    }

    /// Headless stores need a fresh anonymous generation after logout so later
    /// tests/previews still operate while every pre-clear lease stays stale.
    func rotateOwnedAuthenticatedSessionBoundary() {
        guard ownsAuthenticatedSessionRegistry else { return }
        authenticatedSessionRegistry.invalidate()
        authenticatedSessionRegistry.activate(ownerID: "_anonymous")
    }

    func awaitAuthenticatedSessionQuiescence() async {
        let tasks = [medicationsFanoutTask, complianceRefreshTask].compactMap { $0 }
        for task in tasks {
            await task.value
        }
    }

    /// **R5 — extend the local medication reminders without the network.**
    ///
    /// Single-occurrence reminders (a short course, every N weeks, cyclic …)
    /// reach only as far as the last reconcile armed them. A background wake —
    /// BGProcessing, BGAppRefresh, a silent push, an action on a reminder — is
    /// often the only time the app runs for days, and it may have no network.
    /// This runs the same reconcile the foreground load ends with
    /// (``reconcileSpeziSchedulerIfAvailable()``), from the list already in
    /// memory or, in a process the wake just launched, from the SWR cache.
    ///
    /// Fenced like a load: nothing happens without a current session lease, and
    /// a cached list read while the account changed is dropped. A list the store
    /// already holds is never replaced by the cached one.
    ///
    /// - Returns: `true` when a reconcile ran.
    @discardableResult
    func topUpRemindersFromCache() async -> Bool {
        guard let sessionLease = captureAuthenticatedSessionLease() else { return false }
        if hasLoadedMedications || !medications.isEmpty {
            await primeTodayIntakesFromCache(sessionLease)
            reconcileForWake()
            return true
        }
        guard let swr,
              let cached = await swr.peek(.medicationsList, as: [Medication].self) else { return false }
        guard authenticatedEffectIsCurrent(sessionLease) else { return false }
        // A load may have published while the cache was read; it wins.
        if medications.isEmpty {
            medications = cached.value
            contract.hasStoredList = true
        }
        await primeTodayIntakesFromCache(sessionLease)
        reconcileForWake()
        return true
    }

    /// **1.7 — a wake reconciles from what it can know.** A process the wake
    /// just launched holds no today rows, so the planners saw every dose as
    /// open. The row on disk comes in first (with the instant it was written
    /// as its `asOf`), then the ledger of the notification extension.
    private func primeTodayIntakesFromCache(_ sessionLease: AuthenticatedSessionLease) async {
        guard doseConfirmation.asOf == nil, todayIntakes.isEmpty, let swr else { return }
        let generation = mutationGeneration
        guard let cached = await swr.peek(todayIntakesKey, as: [MedicationIntake].self),
              authenticatedEffectIsCurrent(sessionLease),
              // A load or a mark published while the cache was read; it wins.
              doseConfirmation.asOf == nil, todayIntakes.isEmpty, mutationGeneration == generation else { return }
        // A second early, so the load's own read of this row still counts
        // as at least as new (``acceptsCachedTodayIntakes(cachedAt:)``).
        let cachedAt = cached.updatedAt.addingTimeInterval(-1)
        contract.todayListAsOf = nil
        todayIntakes = Self.foldingResolvedDoses(
            resolvedDoseLedger.read(), into: cached.value, asOf: cachedAt, reopenings: resolvedDoseLedger.reopenings()
        )
        doseConfirmation.asOf = cachedAt
    }

    /// The wake's reconcile. Without a confirmed dose state (a fresh answer
    /// or a cached row inside ``doseConfirmationWindow``) it may only remove
    /// for today: the Live Activity reconcile reads
    /// ``wakeReconcileRemovesOnly`` and starts or confirms nothing. Reminders
    /// and alarms are planned as before, minus every slot known as resolved,
    /// so no open dose loses its reminder.
    private func reconcileForWake(now: Date = .now) {
        foldResolvedDoseLedger()
        contract.wakeRemovesOnly = !isDoseStateConfirmed(now: now)
        defer { contract.wakeRemovesOnly = false }
        reconcileSpeziSchedulerIfAvailable()
    }
}

extension MedicationsStore {
    /// Today's dose state matches the server closely enough to act on it.
    func isDoseStateConfirmed(now: Date = .now) -> Bool {
        DoseStateConfirmation.isCurrent(asOf: doseConfirmation.asOf, now: now, window: Self.doseConfirmationWindow)
    }

    /// `true` while a wake reconciles from an unconfirmed dose state.
    var wakeReconcileRemovesOnly: Bool {
        contract.wakeRemovesOnly
    }

    /// Ledger entries no today row carries: a process without today's rows
    /// (a cold wake, no cache) still knows these doses as resolved. Entries
    /// the last server answer supersedes are left out, like in the fold.
    var ledgerOnlyResolvedDoses: [ResolvedDose] {
        let asOf = doseConfirmation.asOf
        let listAsOf = contract.todayListAsOf
        let rows = todayIntakes
        return resolvedDoseLedger.read().filter { dose in
            guard dose.isNewer(than: asOf, listAsOf: listAsOf) else { return false }
            return !rows.contains { intake in
                intake.medicationId == dose.medicationId
                    && (intake.id == dose.intakeId
                        || abs(dose.slotAt.timeIntervalSince(intake.doseState?.slotInstant ?? intake.scheduledAt))
                        <= ResolvedReminderPlan.driftTolerance)
            }
        }
    }

    /// What the planners (critical alarms, Spezi reminders) treat as
    /// resolved: the store's slots plus the ledger's own.
    var plannerResolvedSlots: [MedicationReminderCompletion.ResolvedSlot] {
        allResolvedSlots + ledgerOnlyResolvedDoses.map { .init(medicationId: $0.medicationId, scheduledAt: $0.slotAt) }
    }
}

extension MedicationsStore {
    /// **#191 — the freshness check runs in a task the store owns**, so the
    /// foreground pass's deadline cannot cancel it. A check already running is
    /// reused; `clearOnLogout` cancels it (``resetFreshness()``), and the
    /// reload inside captures its own session lease.
    func startFreshnessCheck(_ check: @escaping @MainActor () async -> Void) {
        guard contract.freshnessCheck == nil else { return }
        contract.freshnessCheck = _Concurrency.Task { @MainActor [weak self] in
            await check()
            self?.contract.freshnessCheck = nil
        }
    }
}

// 1.7: the store's owned tasks and background effects of the dose
// confirmation (``DoseStateConfirmation``), kept with the other session-fenced
// tasks of the store.
extension MedicationsStore {
    /// Raises the hold and arms its cap (``doseConfirmationHoldCap``).
    func beginDoseHold(now: Date = .now) {
        doseConfirmation.holdGeneration &+= 1
        let generation = doseConfirmation.holdGeneration
        if !doseConfirmation.isPending {
            doseConfirmation.isPending = true
            doseConfirmation.pendingSince = now
        }
        contract.doseHold?.cancel()
        contract.doseHold = _Concurrency.Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.doseConfirmationHoldCap))
            guard !Task.isCancelled, let self, doseConfirmation.holdGeneration == generation else { return }
            settleDoseHold(reason: "cap")
        }
    }

    /// Logout: the repository drops the today read it holds for
    /// `If-None-Match` (rows, `ETag`, `HealthLog-As-Of`). The task touches
    /// the repository only, never the store.
    func forgetTodayRead() {
        let repo = repo
        _Concurrency.Task { await repo.forgetTodayRead() }
    }

    /// Waits until the SWR rows of the last answers are on disk. A background
    /// wake (silent push, relay, BGAppRefresh) calls it before it ends, so the
    /// next cold start paints the state the wake learned.
    func persistPendingCacheWrites() async {
        await swr?.drainPendingWrites()
    }

    /// **The one ending.** In order: the ledger forgets the slot (and the
    /// write key, should the entry sit on another slot), the rows of the take
    /// leave today's list, badge, widget, Live Activity, reminders and alarms
    /// are told, the caches follow, and today is read again so the server's
    /// answer stands at once.
    ///
    /// `landed` says whether the server's today list changed with it. It did
    /// not for a delete that waits in the outbox (the same ending,
    /// optimistically; a read would only bring back the take the server
    /// still holds until the outbox has delivered) and for a mark that was
    /// cancelled in the outbox before it ever went out. Then nothing is read.
    func finishIntakeTakenBack(_ takenBack: IntakeTakenBack, landed: Bool, sessionLease: AuthenticatedSessionLease) async {
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        let slotAt = Self.slot(of: takenBack, in: todayIntakes)
        forgetTake(takenBack, slotAt: slotAt)
        let gone = Self.rowsSettled(by: takenBack, slotAt: slotAt, in: todayIntakes)
        if !gone.isEmpty {
            bumpMutationGeneration() // Protect this optimistic removal
            todayIntakes.removeAll { gone.contains($0.id) }
        }
        // The slot is open again, also when only the ledger held the take.
        onIntakesDidChange?()
        if let swr {
            // Written through, not invalidated: an invalidated today key
            // flashes empty on the next observe.
            if !gone.isEmpty { await swr.writeThrough(todayIntakesKey, value: todayIntakes) }
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
            await swr.invalidate(intakeSiblingKeys)
            guard authenticatedEffectIsCurrent(sessionLease) else { return }
        }
        if landed { readTodayAfterDelete() }
    }

    /// Beta 328 (dose truth): after a landed delete the server's today counts
    /// at once, not only after the next foreground or pull. `load` captures
    /// its own lease.
    func readTodayAfterDelete() {
        _Concurrency.Task { @MainActor [weak self] in await self?.load(force: true) }
    }

    /// The outbox gave up a delete the server refused (`409`: changed since).
    /// The dose had been shown open while the delete waited, and the take
    /// stands: read it at once, or it could be taken twice.
    func readTodayAfterRefusedDelete(_ notices: [OutboxDiscardNotice]) {
        let kind = OutboxQueue.Operation.Kind.deleteIntake.rawValue
        guard notices.contains(where: { $0.kind == kind && $0.reason == .serverRejected }) else { return }
        readTodayAfterDelete()
    }

    /// The server refused to take a mark back: its row replaces the mark put
    /// back on screen. A read that works clears the notice, so it is set again.
    func readTodayKeepingNotice(_ sessionLease: AuthenticatedSessionLease) async {
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        let notice = error
        await load(force: true)
        guard authenticatedEffectIsCurrent(sessionLease) else { return }
        // Why nothing was undone matters more than a read that failed after it.
        error = notice ?? error
    }

    /// **1.7 (R1 #8)** — a mark the server refused. Without a take there the
    /// row returns to what it was; with one (`alreadyTaken`) reopening it
    /// stood the dose there as open again, so it shows taken at the server's
    /// time and the reload brings the real row.
    func settleRefusedMark(intakeId: String, original: MedicationIntake, already: MedicationAlreadyTaken?) {
        if let idx = todayIntakes.firstIndex(where: { $0.id == intakeId }) {
            todayIntakes[idx] = already.map { Self.alreadyTakenRow(original, $0) } ?? original
        }
        onIntakesDidChange?()
        guard already != nil else { return }
        _Concurrency.Task { @MainActor [weak self] in await self?.load(force: true) }
    }
}
