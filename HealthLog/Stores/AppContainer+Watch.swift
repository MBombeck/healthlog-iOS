import Foundation

extension AppContainer {
    /// **Wire the watchOS companion onto the live stores.**
    ///
    /// The watch is a thin remote: it sends `WatchAction`s the phone funnels
    /// into the EXISTING server-first store methods, and renders a
    /// `WatchSnapshot` the phone re-pushes on every relevant store change.
    /// This method:
    ///   1. teaches the coordinator how to build the current snapshot
    ///      (`snapshotProvider`),
    ///   2. wires the two action closures onto `MedicationsStore.mark` +
    ///      `MoodStore.log` (canonical paths — no parallel write path),
    ///   3. chains a re-push onto `onIntakesDidChange` / `onEntriesDidChange`
    ///      (composing with the widget refresh already on those slots), so a
    ///      mark made anywhere — phone, widget, watch — loops a fresh snapshot
    ///      back to the watch,
    ///   4. activates the session (last, after the closures exist).
    static func wireWatchCompanion(
        coordinator: WatchSessionCoordinator,
        medicationsStore: MedicationsStore,
        moodStore: MoodStore,
        measurementsStore: MeasurementsStore,
        keychain: KeychainStoring
    ) {
        // WW/F4 — the phone can accept a watch write when it's signed in (has a
        // server token).
        // #9 — every snapshot names the account it was built for, and an
        // action tapped on another account's snapshot is dropped.
        coordinator.ownerHashProvider = { WatchOwnerHash.of(userID: keychain.getString(forKey: KeychainKey.userID)) }
        coordinator.snapshotProvider = { [weak medicationsStore, weak moodStore, weak coordinator] in
            guard let medicationsStore else { return .placeholder }
            let hasToken = keychain.getString(forKey: KeychainKey.authToken) != nil
            let canLog = hasToken
            guard WatchSnapshotPushGate.allowsPush(
                signedIn: canLog,
                hasLoadedMedications: medicationsStore.hasLoadedMedications,
                hasLoadedTodayList: coordinator?.hasSeenTodayIntakes ?? false,
                listIsFromToday: medicationsStore.hasListOfToday
            ) else { return nil }
            return watchSnapshot(
                medicationsStore: medicationsStore, moodStore: moodStore, coordinator: coordinator, signedIn: canLog
            )
        }

        // H2: when the watch app opens (session reachable or activated) a dose
        // state older than the window is reloaded; the answer pushes again.
        coordinator.doseStateRefresh = { [weak medicationsStore] in
            medicationsStore?.refreshDoseStateIfStale()
        }

        coordinator.onMarkIntake = { [weak medicationsStore] intakeId, status, at, dose in
            guard let medicationsStore else { return .failed }
            return await handleWatchMark(intakeId: intakeId, status: status.intakeStatus, at: at, dose: dose, in: medicationsStore)
        }

        coordinator.resolvedSince = { [weak medicationsStore] instant in
            (medicationsStore?.ledgerDoses ?? []).filter { $0.speaks(after: instant) }.map {
                (WatchDoseRef(medicationID: $0.medicationId, slot: $0.slotAt), $0.wasTaken)
            }
        }

        coordinator.onLogMood = { [weak moodStore] score, at in
            guard let moodStore else { return .failed }
            let result = await moodStore.logReturningOutcome(score: score, tags: [], note: nil, recordedAt: at)
            return result.outcome.watchAckOutcome
        }

        // Quick-capture a manual measurement from the wrist through the SAME
        // server-first capture path the app's `MeasureSheet` uses (server write
        // + Outbox + HK mirror). The watch never holds a token or talks to the
        // server itself — it just hands the phone a kind + value.
        coordinator.onLogMeasurement = { [weak measurementsStore] kind, value, secondary, at in
            guard let measurementsStore else { return .failed }
            let measured = kind.measurementValue(value: value, secondary: secondary)
            let outcome = await measurementsStore.captureReturningOutcome(
                kind: kind.metricKind,
                value: measured,
                note: nil,
                recordedAt: at
            )
            // A worrying value from the wrist keeps the review prompt quiet too.
            ReviewPromptCoordinator.live.noteMeasurement(
                kind: kind.metricKind, value: measured, glucoseContext: nil, outcome: outcome
            )
            return outcome.watchAckOutcome
        }

        // WW/F7 — re-push the snapshot to the watch whenever the medication
        // intakes change, but COALESCE a burst (e.g. "mark all taken") into a
        // single push (compose onto the existing widget-refresh closure).
        let prevIntakes = medicationsStore.onIntakesDidChange
        medicationsStore.onIntakesDidChange = { [weak coordinator, weak medicationsStore] in
            prevIntakes?()
            // A tap before the list is there fires this too; its one row is
            // not the day.
            if medicationsStore?.hasListOfToday == true { coordinator?.hasSeenTodayIntakes = true }
            coordinator?.pushCurrentCoalesced()
        }

        // …and whenever the mood entries change.
        let prevMood = moodStore.onEntriesDidChange
        moodStore.onEntriesDidChange = { [weak coordinator] in
            prevMood?()
            coordinator?.pushCurrentCoalesced()
        }

        coordinator.activate()
    }

    /// **A dose marked on the wrist (#9, D3 #10).**
    ///
    /// The watch names the dose by the id of the snapshot it was tapped on. A
    /// durable transfer can wake the app before today's list has loaded (or
    /// after it was replaced), and the store's quick mark then found no row
    /// and answered "saved" without writing anything. The list is loaded
    /// first (``watchTarget(for:dose:in:)``); a dose that cannot be told
    /// after that is answered `failed`, so the wrist says "not saved" instead
    /// of showing a check the server never got.
    ///
    /// `at` is the tap time: the dose is recorded as taken then, not when the
    /// transfer arrived.
    @MainActor
    static func markWatchIntake(
        intakeId: String,
        status: IntakeStatus,
        at: Date,
        in store: MedicationsStore
    ) async -> MedicationsStore.WriteOutcome {
        await markWatchIntakeReturningUndo(intakeId: intakeId, status: status, at: at, in: store).outcome
    }

    /// A dose marked on the wrist: written through the phone's store, and a
    /// take is offered for undo on the next open, bound to the row it wrote
    /// (#188 (7), R1 (1)).
    @MainActor
    static func handleWatchMark(
        intakeId: String,
        status: IntakeStatus,
        at: Date,
        dose: WatchDoseRef? = nil,
        in store: MedicationsStore
    ) async -> WatchAckOutcome {
        let result = await markWatchIntakeReturningUndo(intakeId: intakeId, status: status, at: at, dose: dose, in: store)
        if status == .taken, let slot = result.slot, result.outcome.didLand {
            ExternalTakeLog().record(
                medicationId: slot.medicationID,
                scheduledFor: slot.slot,
                source: .watch,
                binding: result.undo.flatMap(Self.externalTakeBinding(for:)),
                mark: result.undo?.mark
            )
        }
        return result.outcome.watchAckOutcome
    }

    /// What a wrist tap wrote: the outcome, the way back (R1 (1)) and the
    /// slot it was about.
    struct WatchMarkResult {
        let outcome: MedicationsStore.WriteOutcome
        var undo: MedicationsStore.IntakeMarkUndo?
        var slot: WatchDoseRef?

        static func refused(_ reason: String) -> WatchMarkResult {
            WatchMarkResult(outcome: .failed(.unknown(reason)))
        }
    }

    @MainActor
    static func markWatchIntakeReturningUndo(
        intakeId: String,
        status: IntakeStatus,
        at: Date,
        dose: WatchDoseRef? = nil,
        in store: MedicationsStore
    ) async -> WatchMarkResult {
        let at = min(at, Date())
        var target = await watchTarget(for: intakeId, dose: dose, in: store)
        // A take stands: "later" or "skip" tapped on an older picture of the
        // day never takes it back, wherever the dose was taken meanwhile.
        if status != .taken, var named = target {
            // A row of the evening's list after midnight is no dose of today.
            if named.isRow, !store.hasListOfToday {
                named = .slot(named.dose)
                target = named
            }
            guard await store.confirmsUntaken(
                medicationId: named.dose.medicationID, slotAt: named.dose.slot, tappedAt: at, isInToday: named.isRow,
                isSkip: status == .skipped, within: watchListWait
            ) else {
                return .refused("watch dose taken meanwhile, or not known to be untaken")
            }
            // The list may have been read just now: its row, not the old one.
            if named.isRow { target = watchRow(intakeId, slot: named.dose, in: store).map { .row($0) } }
        }
        switch target {
        case nil:
            HLLog.watch.warning("watch dose not in today's list after a reload — not marked")
            return .refused("watch dose not found")
        case let .row(row):
            let result = await store.markIntakeQuickReturningUndo(intakeId: row.id, status: status, now: at, keepsTake: true)
            // Success without a write of our own: only what the row says now
            // is worth a "saved".
            let written = result.undo != nil || store.todayIntakes.first { $0.id == row.id }?.status == status
            guard result.outcome != .success || written else { return .refused("watch dose left the list") }
            return WatchMarkResult(
                outcome: result.outcome, undo: result.undo, slot: WatchDoseRef(medicationID: row.medicationId, slot: row.scheduledAt)
            )
        case let .slot(slot):
            // More than six hours ahead a take without a row is an extra
            // dose, and the dose itself would stay open.
            if status == .taken, DoseTakeRule.binding(slot: slot.slot, takenAt: at) == .extraDose {
                HLLog.watch.warning("watch dose far ahead without a row — not marked")
                return .refused("watch dose too far ahead")
            }
            let id = MedicationIntake.synthesizedPlaceholderID(medicationId: slot.medicationID, scheduledAt: slot.slot)
            let result = await store.markIntakeQuickReturningUndo(intakeId: id, status: status, now: at)
            return WatchMarkResult(outcome: result.outcome, undo: result.undo, slot: slot)
        }
    }

    /// What a dose tapped on the wrist is on this phone.
    enum WatchTarget {
        /// A row of the list.
        case row(MedicationIntake)
        /// No row: the slot is booked through the placeholder path, which the
        /// server does at most once.
        case slot(WatchDoseRef)

        var dose: WatchDoseRef {
            switch self {
            case let .row(row): WatchDoseRef(medicationID: row.medicationId, slot: row.slotAt)
            case let .slot(slot): slot
            }
        }

        var isRow: Bool {
            if case .row = self { true } else { false }
        }
    }

    /// How long a tap waits for today's list. Then it is booked by its slot,
    /// which lands in the outbox, before the system ends the run.
    static let watchListWait: TimeInterval = 8

    /// **#366** — the row of the tapped dose, by its id or by medication
    /// and slot. Without one, and without today's list, the list is read
    /// first: a tap booked past it made the day look like one dose.
    @MainActor
    static func watchTarget(for intakeId: String, dose: WatchDoseRef?, in store: MedicationsStore) async -> WatchTarget? {
        let isPlaceholder = intakeId.hasPrefix(MedicationIntake.synthesizedPlaceholderPrefix)
        let slot = MedicationsStore.parseSynthesizedPlaceholderID(intakeId)
            .map { WatchDoseRef(medicationID: $0.medicationId, slot: $0.scheduledAt) } ?? dose
        if let row = watchRow(intakeId, slot: slot, in: store) { return .row(row) }
        if !store.hasListOfToday || !isPlaceholder {
            let load = Task { await store.load(force: true) }
            // The load goes on when the wait is over; only the wait ends.
            _ = await MedicationFreshnessDeadline.run(seconds: watchListWait) {
                await OwnedReloadWait.untilDoneOrCancelled(load)
            }
            if let row = watchRow(intakeId, slot: slot, in: store) { return .row(row) }
        }
        guard let slot else { return nil }
        // A dose of today that is gone from today's own list was removed.
        if !isPlaceholder, store.hasListOfToday,
           MedicationDayKey.string(for: slot.slot, timeZone: store.profileTimeZone) == store.accountDayKey { return nil }
        return .slot(slot)
    }

    @MainActor
    private static func watchRow(_ intakeId: String, slot: WatchDoseRef?, in store: MedicationsStore) -> MedicationIntake? {
        let rows = store.todayIntakes.filter { !$0.isSynthesizedPlaceholder }
        return rows.first { $0.id == intakeId } ?? slot.flatMap { slot in
            rows.first {
                $0.medicationId == slot.medicationID && abs($0.scheduledAt.timeIntervalSince(slot.slot)) <= 5 * 60
            }
        }
    }

    /// "I took my Lisinopril" to Siri means the dose the card's button means.
    @MainActor
    static func wireSpokenTake(to store: MedicationsStore) {
        MarkMedicationTakenIntent.meantDose = { [weak store] in
            switch await store?.spokenTapDose(medicationId: $0) {
            case let .dose(row): .slot(row.slotAt)
            // Hours ahead the server tells a repeated take from an extra dose.
            case let .ask(row): MedicationTapDose.isInReach(row.slotAt, now: .now)
                ? .secondTap(row.slotAt, named: MedicationDetailDoseActions.slotLabel(row, now: .now)) : nil
            case .none?, nil: nil
            }
        }
    }

    /// **Feed the watch-face score-ring +
    /// latest-measurement complications.**
    ///
    /// Runs AFTER `wireWatchCompanion` (the watch session is wired early in
    /// `AppContainer` init, before the score / settings stores exist). Teaches
    /// the coordinator to read the latest server health score + the newest
    /// measurement (formatted via the live unit preferences) when it builds a
    /// snapshot, and chains a coalesced re-push onto each store's change slot so
    /// a fresh score / measurement loops a new snapshot to the watch.
    ///
    /// Mirrors the server value verbatim (never recomputes the score) and reuses
    /// the SAME glance formatters the phone widgets use — one formatting path, no
    /// drift between phone widget and watch complication.
    static func wireWatchGlances(
        coordinator: WatchSessionCoordinator,
        healthScoreStore: HealthScoreStore,
        measurementsStore: MeasurementsStore,
        unitPreferences: @escaping @MainActor () -> UnitPreferences
    ) {
        coordinator.unitPreferencesProvider = { unitPreferences() }
        coordinator.scoreProvider = { [weak healthScoreStore] in
            WatchSnapshot.HealthScoreGlance.make(from: healthScoreStore?.score, asOf: healthScoreStore?.scoreAsOf)
        }
        // #366: the readings a widget can be set to. A deleted reading
        // must not stay behind in the ones kept from before.
        let page = RecentPageMemory()
        coordinator.readingsProvider = { [weak measurementsStore] known in
            guard let measurementsStore else { return known }
            defer { page.deletedKinds = [] }
            return WatchReading.current(
                page: measurementsStore.recent,
                known: known,
                pageIsComplete: measurementsStore.lastUpdatedAt != nil && measurementsStore.recent.count < 400,
                deletedKinds: page.deletedKinds,
                units: unitPreferences()
            )
        }
        coordinator.latestMeasurementProvider = { [weak measurementsStore] in
            // See the widget glance: the complication shows the
            // newest reading this build can name, never the sentinel.
            let latest = Measurement.latestNamedReading(in: measurementsStore?.recent ?? [])
            return WatchSnapshot.LatestMeasurement.make(from: latest, units: unitPreferences())
        }

        let prevScore = healthScoreStore.onScoreDidChange
        healthScoreStore.onScoreDidChange = { [weak coordinator] score in
            prevScore?(score)
            coordinator?.pushCurrentCoalesced()
        }

        let prevRecent = measurementsStore.onRecentDidChange
        measurementsStore.onRecentDidChange = { [weak coordinator] recent in
            prevRecent?(recent)
            page.deletedKinds.formUnion(WidgetSnapshot.MetricGlance.deletedKinds(previous: page.rows, current: recent))
            page.rows = recent
            coordinator?.pushCurrentCoalesced()
        }
    }

    /// **#366 — what the watch can only say with the rest of the
    /// container**: which stores have answered, the Home rings, the modules
    /// that are off, and the reload when the watch app opens.
    func wireWatchData() {
        let watch = watchSession
        let medications = medicationsStore
        let score = healthScoreStore
        let measurements = measurementsStore
        let mood = moodStore
        let digest = serverStatsStores.dailyDigest
        let gate = moduleGate

        watch.loadedPartsProvider = { [weak score, weak measurements, weak mood, weak digest] in
            WatchLoadedParts(
                score: score?.lastFetched != nil,
                readings: measurements?.lastUpdatedAt != nil,
                mood: mood?.hasLoadedEntries == true,
                rings: digest?.digest != nil
            )
        }
        watch.ringsProvider = { [weak digest, weak gate] in
            guard let digest, digest.digest != nil else { return nil }
            return WatchRing.current(
                digest: digest.digest, morning: digest.morning, day: digest.loadedDayKey,
                isModuleEnabled: { gate?.isEnabled($0) ?? true }
            )
        }
        watch.disabledModulesProvider = { [weak gate] in
            (gate?.modules ?? [:]).filter { !$0.value }.keys.sorted()
        }
        gate.observeModules { [weak watch] _, _ in watch?.pushCurrentCoalesced() }
        digest.onDidLoad = { [weak watch] in watch?.pushCurrentCoalesced() }

        watch.doseReload = { [weak medications] in
            // The widget tap that woke the app is done; this keeps it running
            // for the few seconds the read takes.
            guard let medications else { return }
            _ = try? await UIKitBackgroundExecutionLease().withLease(named: "hl.watch.doses") {
                await medications.load(force: true)
                await Self.criticalAlarmReconcilesSettled()
            }
        }
        watch.dataRefresh = { [weak medications, weak score, weak measurements, weak mood, weak digest] in
            // The doses first: they are what a wrist is raised for.
            await medications?.load(force: true)
            guard let score, let measurements, let mood, let digest else { return }
            async let scoreRead: Void = score.load()
            async let page: Void = measurements.load(force: true)
            async let moods: Void = mood.revalidateIfStale()
            async let rings: Void = digest.refreshIfStale()
            _ = await (scoreRead, page, moods, rings)
        }
    }

    /// **#366 (F7)** — a dose any surface of this phone recorded reaches
    /// the store and the watch: the widget, the control, the Live Activity,
    /// Siri, the alarm and the notification action write past the medication
    /// store. Runs after the Live Activity owners took the hook, whose endings
    /// stay. The write returns once AlarmKit has the change, or the app sleeps
    /// again before the alarm of the dose is off.
    ///
    /// Often the tap is what started the app, and the store holds no list yet.
    /// The list then comes from the disk first: it silences this dose and
    /// leaves the alarms and the snooze of every other medication as they are.
    /// Without one on the disk nothing is replanned before the list was read.
    func wireWatchOwnDoses() {
        Self.wireWatchOwnDoses(watch: watchSession, medicationsStore: medicationsStore)
    }

    static func wireWatchOwnDoses(watch: WatchSessionCoordinator, medicationsStore: MedicationsStore) {
        let endings = OwnDoseWrite.onRecorded
        OwnDoseWrite.onRecorded = { [weak watch, weak medicationsStore] dose in
            let changed = medicationsStore?.settleOwnDose(dose) ?? false
            watch?.doseWasRecorded()
            await endings?(dose)
            guard changed, let medicationsStore else { return }
            if !medicationsStore.hasMedicationList { await medicationsStore.topUpRemindersFromCache() }
            await criticalAlarmReconcilesSettled()
        }
        OwnDoseWrite.onGivenUp = { [weak watch, weak medicationsStore] dose, replacedTake in
            medicationsStore?.reopenGivenUp(dose, replacedTake: replacedTake)
            watch?.doseWasGivenUp()
        }
        OwnDoseWrite.onEdited = { [weak medicationsStore] eventId, updated, slotBefore in
            medicationsStore?.settleReplayedEdit(of: eventId, updated, from: slotBefore)
        }
    }

    /// **Privacy H4 — wipe the watch on logout / account deletion.**
    ///
    /// `performFullLocalLogout` previously had NO WatchConnectivity step, so the
    /// previous user's medication names / doses / mood / latest measurement
    /// lingered in the watch app and its complications (persisted in the watch's
    /// App Group `watch-snapshot.json`) until user B signed in and the first
    /// fresh snapshot landed. `MedicationsStore.clearOnLogout` empties its arrays
    /// WITHOUT firing `onIntakesDidChange`, so the change-driven re-push never
    /// fires — this explicit reset is the robust fix and needs no change to the
    /// (out-of-scope) store internals.
    ///
    /// Pushes the PHI-free placeholder on every logout reason. Best-effort — the
    /// coordinator swallows WC failures so the cascade always proceeds.
    func resetWatchSnapshotOnLogout() {
        watchSession.pushLogoutReset()
    }

    /// The snapshot the watch renders. "Today" is the account's day, the same
    /// zone the medication list is anchored on, for doses and mood alike.
    /// H2: it carries when the doses last matched the server, which a mood or
    /// score change does not move.
    static func watchSnapshot(
        medicationsStore: MedicationsStore,
        moodStore: MoodStore?,
        coordinator: WatchSessionCoordinator?,
        signedIn: Bool,
        now: Date = .now
    ) -> WatchSnapshot {
        let calendar = WatchSnapshot.dayCalendar(accountTimeZone: medicationsStore.profileTimeZone)
        // #366 (F7): a dose a widget or the Live Activity recorded is in
        // the shared ledger before the store reads it from the server.
        let ledger = medicationsStore.ledgerDoses
        let intakes = MedicationsStore.foldingResolvedDoses(
            ledger, into: medicationsStore.derivedTodayIntakes, asOf: medicationsStore.doseConfirmation.asOf,
            listAsOf: medicationsStore.contract.todayListAsOf, reopenings: medicationsStore.resolvedDoseLedger.reopenings(), now: now
        )
        let resolved = medicationsStore.resolvedDosesOfOtherDays(now: now)
        let medications = medicationsStore.settlingNextDose(of: medicationsStore.medications, now: now)
        let owner = coordinator?.ownerHashProvider?()
        let readings = coordinator?.currentReadings(ownerHash: owner)
        let snapshot = WatchSnapshot.make(
            medications: medications,
            derivedIntakes: intakes,
            openBefore: medicationsStore.openDosesOfDayBefore(now: now),
            resolvedElsewhere: resolved,
            recentMoods: moodStore?.entries ?? [],
            moodCountToday: moodStore?.todayCount(now: now, calendar: calendar) ?? 0,
            signedIn: signedIn,
            // Fold the latest score + newest
            // measurement glances (wired lazily by `wireWatchGlances` after
            // those stores exist) into the snapshot the watch complications
            // read. Absent when not yet wired → complications show em-dash.
            healthScore: coordinator?.scoreProvider?(),
            latestMeasurement: coordinator?.latestMeasurementProvider?()
                // A page of step samples alone names no reading (F11).
                ?? readings?.map(\.glance).latestReading.map(WatchSnapshot.LatestMeasurement.init),
            // The wrist enters every value in the unit the app shows.
            units: coordinator?.unitPreferencesProvider?() ?? .standard,
            ownerHash: owner,
            dosesAsOf: medicationsStore.doseConfirmation.asOf,
            extras: WatchSnapshotExtras(
                upcomingDoses: WatchSnapshot.upcomingDoses(
                    medications: medications, intakes: intakes + resolved, now: now, calendar: calendar
                ),
                readings: readings,
                personal: coordinator?.currentPersonal(ownerHash: owner),
                kindsWithoutReading: WatchValueKind.withoutReading(in: readings),
                rings: coordinator?.ringsProvider?(),
                medications: WatchSnapshot.medicationNames(medicationsStore.medications),
                disabledModules: coordinator?.disabledModulesProvider?(),
                timeFormat: HLTimeFormat.current().rawValue,
                hidesMedicationNames: LockScreenPrivacy.hideMedicationName(),
                settledBefore: WatchSnapshot.settledBefore(rows: resolved, ledger: ledger, now: now, calendar: calendar)
            ),
            now: now,
            calendar: calendar
        )
        // F6: what no store has loaded yet stays as the watch had it.
        return snapshot
            .markingUnsynced(ledger.filter(\.isAwaitingUpload).map { WatchDoseRef(medicationID: $0.medicationId, slot: $0.slotAt) })
            .keepingKnown(
                from: coordinator?.knownSnapshot(),
                loaded: coordinator?.loadedPartsProvider?() ?? .all,
                calendar: calendar
            )
            .fitted()
    }
}

extension AppContainer {
    /// R1 (1) — what ties a take from the wrist to its row: the real row it
    /// marked, or the row (or key) the slot's first write created.
    nonisolated static func externalTakeBinding(for undo: MedicationsStore.IntakeMarkUndo) -> ExternalTakeLog.Binding? {
        // Up to 1.8.0 a take that waited was noted by its row alone, and the
        // undo then deleted whatever stood on it.
        guard let mark = undo.mark else { return nil }
        let binding = ExternalTakeLog.Binding(rowID: mark.isAnswered ? mark.rowId : nil, idempotencyKey: mark.writeKey)
        return binding.isEmpty ? nil : binding
    }
}
