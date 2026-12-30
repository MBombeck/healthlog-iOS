#if canImport(ActivityKit)
    import ActivityKit
    import Foundation

    extension AppContainer {
        /// **Drive the medication Live Activity from the
        /// store.**
        ///
        /// Chains onto `MedicationsStore.onIntakesDidChange` (without
        /// clobbering the existing badge-refresh closure) so every time the
        /// medications / today's intakes change, we re-evaluate which dose —
        /// if any — should own the Live Activity, and start / update / end
        /// it accordingly. The actual decision is the pure
        /// ``MedicationLiveActivityPlan`` so it stays unit-testable; this
        /// method is the thin imperative glue + the push-to-start token
        /// subscription kick-off.
        ///
        /// **Idempotent:** the controller's `start` updates an existing
        /// Activity in place rather than stacking duplicates, so calling
        /// `reconcile` after every store load is safe.
        static func wireMedicationLiveActivity(
            controller: MedicationLiveActivityController,
            medicationsStore: MedicationsStore,
            deliveryPreferences: DeliveryPreferencesStore
        ) {
            // Begin listening for push-to-start tokens immediately so the
            // server can later start Live Activities remotely. No-op until
            // the OS delivers a token; harmless when Activities are off.
            controller.observePushToStartToken()
            controller.isSlotResolved = { [weak medicationsStore] medicationId, slot in
                guard let medicationsStore else { return false }
                return MedicationLiveActivityPlan.isResolved(
                    medicationId: medicationId,
                    scheduledFor: slot,
                    intakes: medicationsStore.liveActivityIntakes(),
                    calendar: MedicationLiveActivityPlan.calendar(in: medicationsStore.profileTimeZone)
                )
            }
            // #188 (2): an Activity that outlived the process has no token
            // listener after a cold start. Subscribe the running ones again and
            // drop the tokens of every Activity that is gone.
            _Concurrency.Task { @MainActor [weak controller] in
                await controller?.resubscribeRunningActivities()
            }

            // Compose with any pre-existing closure (badge refresh) so both
            // fire — single-slot callback, so we capture + call through.
            let previousIntakes = medicationsStore.onIntakesDidChange
            medicationsStore.onIntakesDidChange = { [weak controller, weak medicationsStore, weak deliveryPreferences] in
                previousIntakes?()
                // On a cold start today's doses can land before the list they
                // belong to; an empty list then would take back every planned
                // Activity. The list's own arrival reconciles, a sign-out too.
                guard let controller, let medicationsStore, hasList(medicationsStore), let deliveryPreferences else { return }
                Self.reconcileMedicationLiveActivity(
                    controller: controller,
                    medications: medicationsStore.medications,
                    intakes: medicationsStore.liveActivityIntakes(),
                    resolvedSlots: medicationsStore.plannerResolvedSlots,
                    timeZone: medicationsStore.profileTimeZone,
                    isLiveActivityEnabled: deliveryPreferences.enabledPredicate(for: .liveActivity)
                )
            }

            // Also reconcile on medication mutations (not only intake
            // changes). Enabling a medication's per-med "Live-Aktivität" toggle
            // saves via `store.update(...)` → `onMedicationsDidChange`, which
            // previously did NOT touch the Live Activity, so the banner only
            // appeared on the next intake-stream emission. Compose onto that
            // slot too (preserving the pre-existing server-default ingest) so the
            // freshly-saved flag surfaces the dose immediately. Reads happen on
            // the MainActor (the closure is `@MainActor`); the predicate snapshot
            // is read after the ingest so it reflects the new flag.
            let previousMeds = medicationsStore.onMedicationsDidChange
            medicationsStore.onMedicationsDidChange = { [weak controller, weak medicationsStore, weak deliveryPreferences] medications in
                previousMeds?(medications)
                guard let controller, let medicationsStore, let deliveryPreferences else { return }
                // 1.7: a cached list painted before today's doses are confirmed
                // must not start an Activity for a dose taken elsewhere; the
                // settle fires `onIntakesDidChange`, which reconciles.
                guard !medicationsStore.isDoseStateUnconfirmed else { return }
                // 1.7: a wake's top-up without a confirmed dose state only
                // ends what is resolved; it starts and confirms nothing.
                if medicationsStore.wakeReconcileRemovesOnly {
                    let removal = Self.liveActivityRemoval(
                        medications: medicationsStore.medications,
                        intakes: medicationsStore.liveActivityIntakes(),
                        now: .now,
                        timeZone: medicationsStore.profileTimeZone,
                        isLiveActivityEnabled: deliveryPreferences.enabledPredicate(for: .liveActivity)
                    )
                    let ahead = Self.liveActivityAheadForRemoval(
                        medicationsStore: medicationsStore,
                        pass: controller.beginAheadPass(),
                        now: .now,
                        isLiveActivityEnabled: deliveryPreferences.enabledPredicate(for: .liveActivity)
                    )
                    _Concurrency.Task { @MainActor in
                        await Self.applyLiveActivityRemoval(removal, controller: controller)
                        await controller.planAhead(ahead)
                    }
                    return
                }
                Self.reconcileMedicationLiveActivity(
                    controller: controller,
                    medications: medicationsStore.medications,
                    intakes: medicationsStore.liveActivityIntakes(),
                    resolvedSlots: medicationsStore.plannerResolvedSlots,
                    timeZone: medicationsStore.profileTimeZone,
                    isLiveActivityEnabled: deliveryPreferences.enabledPredicate(for: .liveActivity)
                )
            }
        }

        /// Whether an intake change has a medication list to be read against.
        @MainActor
        static func hasList(_ store: MedicationsStore) -> Bool {
            store.hasLoadedMedications || !store.medications.isEmpty
        }

        /// Re-evaluate the Live Activity against the current medications +
        /// intakes. Surfaces the soonest due dose, marks a taken/skipped
        /// dose's Activity as resolved (ending it shortly), and clears the
        /// Activity when nothing qualifies.
        ///
        /// **`timeZone` is the account zone** (`/me`, the store's
        /// `profileTimeZone`), the zone the medication card grades its window
        /// in. Read in the device zone, the Lock Screen could say "due" while
        /// the card, after travel or with a zone set on the web, said late.
        static func reconcileMedicationLiveActivity(
            controller: any MedicationLiveActivityReconciling,
            medications: [Medication],
            intakes: [MedicationIntake],
            resolvedSlots: [MedicationReminderCompletion.ResolvedSlot] = [],
            now: Date = .now,
            timeZone: TimeZone = .current,
            deviceTimeZone: TimeZone = .current,
            isLiveActivityEnabled: (String) -> Bool = { _ in true }
        ) {
            guard controller.areActivitiesEnabled else { return }
            let calendar = MedicationLiveActivityPlan.calendar(in: timeZone)

            // The pure plan decides; the ActivityKit mutations are async, so
            // we hop onto a MainActor task to await them off the synchronous
            // store callback. The per-medication toggle gates which dose may
            // surface (default OFF, opt-in per med — v0.8.5 WFIX-LA). The
            // `isLiveActivityEnabled` predicate is non-escaping, so the decision
            // is computed synchronously here and only the resolved (Sendable)
            // `dose` crosses into the Task — the awaited variant below re-runs
            // the same pure plan for the background path where it can await
            // inline.
            let dose = MedicationLiveActivityPlan.doseToSurface(
                medications: medications,
                intakes: intakes,
                now: now,
                calendar: calendar,
                isLiveActivityEnabled: isLiveActivityEnabled
            )
            let resolved = dose.map {
                MedicationLiveActivityPlan.isResolved(
                    medicationId: $0.medicationId,
                    scheduledFor: $0.scheduledFireDate,
                    intakes: intakes,
                    calendar: calendar
                )
            }

            let ahead = liveActivityAhead(
                pass: controller.beginAheadPass(),
                medications: medications,
                intakes: intakes,
                resolvedSlots: resolvedSlots,
                surfaced: resolved == true ? nil : dose,
                now: now,
                calendar: calendar,
                deviceTimeZone: deviceTimeZone,
                isLiveActivityEnabled: isLiveActivityEnabled
            )

            _Concurrency.Task { @MainActor in
                await applyLiveActivityDecision(
                    controller: controller,
                    dose: dose,
                    isResolved: resolved ?? false,
                    now: now
                )
                await controller.planAhead(ahead)
            }
        }

        /// Awaited variant of ``reconcileMedicationLiveActivity(controller:medications:intakes:now:isLiveActivityEnabled:)``.
        ///
        /// Performs the ActivityKit start / update / end mutations **inline**
        /// (no fire-and-forget `Task`) so the caller can `await` the whole
        /// reconcile. This is the path the background `BGProcessingTask` uses
        /// (v0.16.1 W-LA-BG): a dose that becomes due *while the app is
        /// backgrounded* must have its Live Activity `Activity.request`
        /// completed **before** the BGTask calls `setTaskCompleted` (which can
        /// suspend the process). The synchronous store-callback path keeps using
        /// the fire-and-forget wrapper above so it stays non-blocking.
        @MainActor
        static func reconcileMedicationLiveActivityAwaiting(
            controller: any MedicationLiveActivityReconciling,
            medications: [Medication],
            intakes: [MedicationIntake],
            resolvedSlots: [MedicationReminderCompletion.ResolvedSlot] = [],
            now: Date = .now,
            timeZone: TimeZone = .current,
            deviceTimeZone: TimeZone = .current,
            isLiveActivityEnabled: (String) -> Bool = { _ in true }
        ) async {
            guard controller.areActivitiesEnabled else { return }
            let calendar = MedicationLiveActivityPlan.calendar(in: timeZone)

            let dose = MedicationLiveActivityPlan.doseToSurface(
                medications: medications,
                intakes: intakes,
                now: now,
                calendar: calendar,
                isLiveActivityEnabled: isLiveActivityEnabled
            )
            let resolved = dose.map {
                MedicationLiveActivityPlan.isResolved(
                    medicationId: $0.medicationId,
                    scheduledFor: $0.scheduledFireDate,
                    intakes: intakes,
                    calendar: calendar
                )
            }
            let ahead = liveActivityAhead(
                pass: controller.beginAheadPass(),
                medications: medications,
                intakes: intakes,
                resolvedSlots: resolvedSlots,
                surfaced: resolved == true ? nil : dose,
                now: now,
                calendar: calendar,
                deviceTimeZone: deviceTimeZone,
                isLiveActivityEnabled: isLiveActivityEnabled
            )
            await applyLiveActivityDecision(
                controller: controller,
                dose: dose,
                isResolved: resolved ?? false,
                now: now
            )
            await controller.planAhead(ahead)
        }

        /// #321: the plan for the dose after the surfaced one, which iOS
        /// starts by itself. `mayPlan: false` on a wake without a confirmed
        /// dose state, which only takes back. `pass` is numbered where the
        /// store is read, before anything waits for ActivityKit.
        private static func liveActivityAhead(
            pass: UInt64,
            medications: [Medication],
            intakes: [MedicationIntake],
            resolvedSlots: [MedicationReminderCompletion.ResolvedSlot],
            surfaced: MedicationLiveActivityPlan.DoseActivity?,
            now: Date,
            calendar: Calendar,
            deviceTimeZone: TimeZone,
            isLiveActivityEnabled: (String) -> Bool,
            mayPlan: Bool = true
        ) -> MedicationLiveActivityPlan.Ahead {
            var ahead = MedicationLiveActivityPlan.ahead(
                open: MedicationLiveActivityPlan.openDosesAhead(
                    medications: medications,
                    intakes: intakes,
                    resolvedSlots: resolvedSlots,
                    now: now,
                    calendar: calendar,
                    deviceTimeZone: deviceTimeZone,
                    isLiveActivityEnabled: isLiveActivityEnabled
                ),
                surfaced: surfaced,
                mayPlan: mayPlan
            )
            ahead.pass = pass
            return ahead
        }

        /// The same for the wake that may only remove, read from the store.
        @MainActor
        private static func liveActivityAheadForRemoval(
            medicationsStore: MedicationsStore,
            pass: UInt64,
            now: Date,
            isLiveActivityEnabled: (String) -> Bool
        ) -> MedicationLiveActivityPlan.Ahead {
            liveActivityAhead(
                pass: pass,
                medications: medicationsStore.medications,
                intakes: medicationsStore.liveActivityIntakes(),
                resolvedSlots: medicationsStore.plannerResolvedSlots,
                surfaced: nil,
                now: now,
                calendar: MedicationLiveActivityPlan.calendar(in: medicationsStore.profileTimeZone),
                deviceTimeZone: .current,
                isLiveActivityEnabled: isLiveActivityEnabled,
                mayPlan: false
            )
        }

        /// **1.7 — what a reconcile without a confirmed dose state may do.**
        /// Nothing in the window: every Activity ends, as in the full
        /// reconcile. Otherwise only the Activity of a medication that has a
        /// resolved dose today and no open one in the window ends.
        struct LiveActivityRemoval: Equatable {
            var endsAll = false
            var endMedicationIDs: [String] = []
        }

        /// Pure: the removal for `intakes`. It never names a start.
        static func liveActivityRemoval(
            medications: [Medication],
            intakes: [MedicationIntake],
            now: Date,
            timeZone: TimeZone = .current,
            isLiveActivityEnabled: (String) -> Bool = { _ in true }
        ) -> LiveActivityRemoval {
            let calendar = MedicationLiveActivityPlan.calendar(in: timeZone)
            func surfaces(_ medications: [Medication]) -> Bool {
                MedicationLiveActivityPlan.doseToSurface(
                    medications: medications,
                    intakes: intakes,
                    now: now,
                    calendar: calendar,
                    isLiveActivityEnabled: isLiveActivityEnabled
                ) != nil
            }
            guard surfaces(medications) else { return LiveActivityRemoval(endsAll: true) }
            let resolved = Set(intakes.filter { $0.status == .taken || $0.status == .skipped }.map(\.medicationId))
            let ids = medications.map(\.id).filter { id in
                resolved.contains(id) && !surfaces(medications.filter { $0.id == id })
            }
            return LiveActivityRemoval(endMedicationIDs: ids)
        }

        @MainActor
        static func applyLiveActivityRemoval(
            _ removal: LiveActivityRemoval,
            controller: any MedicationLiveActivityReconciling,
            now: Date = .now
        ) async {
            guard controller.areActivitiesEnabled else { return }
            if removal.endsAll {
                await controller.endAll(dismissalPolicy: .immediate)
            }
            for medicationId in removal.endMedicationIDs {
                await controller.end(
                    medicationId: medicationId,
                    finalStatus: .taken,
                    countdownTarget: now,
                    dismissalPolicy: .default
                )
            }
        }

        /// The wake's Live Activity reconcile against the store: the full
        /// reconcile with a confirmed dose state, the removal without one.
        @MainActor
        static func reconcileMedicationLiveActivityForWake(
            controller: any MedicationLiveActivityReconciling,
            medicationsStore: MedicationsStore,
            now: Date = .now,
            isLiveActivityEnabled: (String) -> Bool
        ) async {
            let intakes = medicationsStore.liveActivityIntakes()
            guard medicationsStore.isDoseStateConfirmed(now: now) else {
                let removal = liveActivityRemoval(
                    medications: medicationsStore.medications,
                    intakes: intakes,
                    now: now,
                    timeZone: medicationsStore.profileTimeZone,
                    isLiveActivityEnabled: isLiveActivityEnabled
                )
                let ahead = liveActivityAheadForRemoval(
                    medicationsStore: medicationsStore,
                    pass: controller.beginAheadPass(),
                    now: now,
                    isLiveActivityEnabled: isLiveActivityEnabled
                )
                await applyLiveActivityRemoval(removal, controller: controller, now: now)
                await controller.planAhead(ahead)
                return
            }
            await reconcileMedicationLiveActivityAwaiting(
                controller: controller,
                medications: medicationsStore.medications,
                intakes: intakes,
                resolvedSlots: medicationsStore.plannerResolvedSlots,
                now: now,
                timeZone: medicationsStore.profileTimeZone,
                isLiveActivityEnabled: isLiveActivityEnabled
            )
        }

        /// Shared ActivityKit mutation step for both reconcile paths: applies
        /// the resolved plan decision (`dose` + whether today's intakes already
        /// resolved it) to the controller. Awaits inline so the background
        /// caller can block on the start before `setTaskCompleted`.
        @MainActor
        private static func applyLiveActivityDecision(
            controller: any MedicationLiveActivityReconciling,
            dose: MedicationLiveActivityPlan.DoseActivity?,
            isResolved: Bool,
            now: Date
        ) async {
            guard let dose else {
                // Nothing due in-window — end any leftover Activity so a
                // stale countdown doesn't linger. This is also the path a
                // dose taken on the WEB takes once a server refresh lands:
                // `doseToSurface` drops the now-taken dose → nothing remains
                // in-window → every running Activity ends (b181 — closes the
                // double-dose gap where the Lock-Screen kept showing "jetzt
                // nehmen" after a remote intake).
                await controller.endAll(dismissalPolicy: .immediate)
                return
            }
            // If today's intakes already resolved this dose
            // (taken/skipped), end with the confirmation frame.
            // Otherwise (re)start/update the pending countdown.
            if isResolved {
                await controller.end(
                    medicationId: dose.medicationId,
                    finalStatus: .taken,
                    countdownTarget: now,
                    dismissalPolicy: .default
                )
            } else {
                // 1.7: one dose owns the Activity. A dose of another medication
                // taken on the web or another device is no longer surfaced, so
                // nothing above names it; without this its Activity stayed on
                // the Lock Screen and counted up as overdue.
                await controller.endAll(except: dose.medicationId, dismissalPolicy: .immediate)
                await controller.start(
                    medicationId: dose.medicationId,
                    medicationName: dose.medicationName,
                    doseText: dose.doseText,
                    scheduledFireDate: dose.scheduledFireDate,
                    // Carry the server-gated overdue verdict the
                    // pure plan computed (mirrors the in-app card) so the
                    // widget renders danger styling from the SAME truth, not
                    // its own `Date.now > countdownTarget`.
                    isOverdue: dose.isOverdue,
                    now: now
                )
            }
        }

        /// Wire the background Live-Activity reconcile hook.
        ///
        /// On every guaranteed-sync `BGProcessingTask` wakeup (after the
        /// med-store reconcile force-loads the current intakes) this reconciles
        /// the medication Live Activity **inline-awaited**, so a dose that
        /// became due while the app was backgrounded for hours gets its Live
        /// Activity STARTED — fixing the operator-reported "LA only appears
        /// after I open + re-background the app" gap. The controller + store are
        /// `@MainActor`, so the `@Sendable` hook hops onto the main actor; the
        /// weak captures make a torn-down container a harmless no-op.
        static func wireLiveActivityBackgroundReconcile(
            backgroundSync: BackgroundSyncCoordinator,
            controller: MedicationLiveActivityController,
            medicationsStore: MedicationsStore,
            deliveryPreferences: DeliveryPreferencesStore
        ) {
            backgroundSync.attachLiveActivityReconcileHook { [weak controller, weak medicationsStore, weak deliveryPreferences] in
                await performBackgroundLiveActivityReconcile(
                    controller: controller,
                    medicationsStore: medicationsStore,
                    deliveryPreferences: deliveryPreferences
                )
            }
        }

        /// `@MainActor` body of the background reconcile hook. Reads the live
        /// store snapshot on the main actor and **awaits** the inline reconcile
        /// so the BGTask blocks on the ActivityKit mutation. A torn-down
        /// container (any weak ref `nil`) is a harmless no-op.
        @MainActor
        private static func performBackgroundLiveActivityReconcile(
            controller: MedicationLiveActivityController?,
            medicationsStore: MedicationsStore?,
            deliveryPreferences: DeliveryPreferencesStore?
        ) async {
            guard let controller, let medicationsStore, let deliveryPreferences else { return }
            // First the relay's Activities (enumerate, report), then the own.
            await controller.relayPass?()
            await reconcileMedicationLiveActivityForWake(
                controller: controller,
                medicationsStore: medicationsStore,
                isLiveActivityEnabled: deliveryPreferences.enabledPredicate(for: .liveActivity)
            )
        }
    }
#endif
