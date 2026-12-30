import Foundation

public extension AppContainer {
    /// Single coalesced entry point for the network-touching
    /// foreground revalidation. Routes the module-map refresh (which since
    /// #115 · 0.2 also carries the `ai` capability block) + APNs push
    /// re-registration through `foregroundNetworkThrottle` so rapid foreground
    /// bounces don't each fire a network request. `RootView` calls this once per
    /// `.active` transition instead of spawning two independent network Tasks.
    ///
    /// A non-forced call inside the throttle window is a no-op; a genuine
    /// re-foreground after the window runs both members concurrently. The caller
    /// supplies the `authenticated` gate (RootView owns `authStore`). Both
    /// members additionally dedup downstream (identical APNs token → no POST;
    /// SWR single-flight on flags), so the throttle is a request-suppression
    /// layer, not a correctness gate.
    @MainActor
    func foregroundNetworkRevalidate(authenticated: Bool, force: Bool = false) async {
        guard authenticated else { return }
        guard foregroundNetworkThrottle.shouldRun(force: force) else { return }
        // Keep the server module map fresh on foreground. Fail-open + the
        // gate recompute drives CycleGate to re-resolve against the new map.
        async let modules: Void = refreshModuleGate()
        // Refresh the Coach unread signal on foreground so a proactive
        // nudge minted while backgrounded lights the dot on return. Gated +
        // SWR-deduped inside the store (coach-off / offline → no call).
        async let nudge: Void = refreshCoachNudge()
        // Re-probe `GET /api/version` so the derived-intake
        // synthesis gate tracks the server the app is actually pointed at (a
        // self-hoster upgrading mid-session, a fresh install whose verdict is
        // still unknown). Fail-quiet: an offline foreground keeps the persisted
        // last-known verdict rather than reverting to the unknown default.
        // Beta 328: only when the last read is stale (the first foreground of
        // a process always reads); a sign-in reads on its own
        // (``refreshServerCapabilitiesAfterSignIn()``).
        async let slots: Void = refreshServerCapabilitiesIfStale()
        // #369: "My value" can show a metric of the person's own.
        async let own: Void = refreshOwnMetrics()
        // The proactive cadence suggestions are inline-sourced (routed from
        // a live coach turn into `coachCadenceSuggestionsStore`), so there is no
        // foreground refresh leg — the dead `GET /api/coach/reminder-suggestions`
        // (always 404) was retired.
        #if canImport(UserNotifications) && canImport(UIKit)
            async let push: Void = notifications.registerForRemoteNotificationsIfAuthorized()
            // #190: the relay offer and this device's relay state.
            async let relay: Void = pushRelay.refresh()
            // #193: keep an installed emergency card pass current.
            async let wallet: Void = refreshEmergencyWallet()
            // #203: the hints closed on another device, and a close made
            // here that has not reached the server yet.
            async let hints: Void = refreshDismissedHints()
            _ = await (modules, nudge, slots, own, push, relay, wallet, hints)
        #else
            async let wallet: Void = refreshEmergencyWallet()
            async let hints: Void = refreshDismissedHints()
            _ = await (modules, nudge, slots, own, wallet, hints)
        #endif
    }

    /// Refresh the "does this server materialise today's dose
    /// slots?" verdict from the public `GET /api/version` endpoint.
    ///
    /// Fail-quiet by design: offline / unreachable / undecodable leaves the
    /// persisted last-known verdict in place. The gate's own unknown-state
    /// default (no synthesis) only applies before the very first successful
    /// probe on an installation — see ``MedicationSlotMaterializationGate``.
    /// Returns the answer's `features`, `nil` when there was no answer or it
    /// came for a server or an account the app has left meanwhile.
    @MainActor
    @discardableResult
    func refreshMedicationSlotGate() async -> [String]? {
        let stillAsked = serverReadFence()
        guard let info = try? await api.fetchServerVersion(), stillAsked() else { return nil }
        medicationSlotGate.apply(info)
        // #191: the medication contract opens on the `features` keys of
        // this same answer, never on its version. Kept in the App Group for
        // the notification extension and the widget.
        MedicationCapabilities.record(info.medicationCapabilities)
        ResolvedSlotsRoute.record(info.features) // contract §3.4: medication.resolved-slots
        RelayFeatures.record(info.features) // #191: push.live-activity-relay and the push keys
        // The app's own keys of the same answer (`day.dose-offset`, the relay
        // operator decision). Before the relay store hears of it: it reads
        // the operator key from here.
        let keysBefore = ServerFeatureKeys.storedValue()
        ServerFeatureKeys.record(info.features)
        // Writes that waited for a feature of this server can go out now.
        if ServerFeatureKeys.storedValue() != keysBefore { await outbox.requestReplay() }
        // #195: the series route was learned on one server version.
        TreatmentSeriesCapability.noteServerVersion(info.version)
        #if canImport(UserNotifications) && canImport(UIKit)
            await pushRelay.serverFeaturesRecorded()
        #endif
        // The same answer decides which server-bound HealthKit
        // types the server can store yet (RMSSD from v1.42). Once it can, an
        // existing installation is asked once for the types that joined
        // after its first sheet (RMSSD on iOS 27, waist since B5 / 1.4).
        // It is also the one record `SyncTriggerContext` reads for V1's
        // `syncTrigger: manual` (v1.42+), so both follow the same answer.
        HealthKitServerTypeGate.record(info)
        // The server's own list of mapped types, when it has
        // one, before anything is asked (cache-first: no extra request while
        // the write-back pass keeps the entry fresh).
        let settingsRepo = settingsRepo
        _ = try? await swr.fetchCachingFirst(.hkSyncConfig, decoding: HealthKitSyncConfig.self) {
            try await HealthKitAcceptedTypes.recording(settingsRepo.healthKitConfig())
        }
        guard stillAsked() else { return nil }
        await hkReadinessStore.requestLateReadAuthorizationIfNeeded()
        #if canImport(HealthKit)
            await fillEmptyProfileHeight()
            mirrorOwedHistory()
        #endif
        return info.features
    }

    /// Foreground / cold-launch SWR-cache maintenance sweep.
    ///
    /// The persistent SWR cache (`Application Support/HealthLog/Cache/cache.sqlite`)
    /// was bounded ONLY by `sweepOlderThan(30 d)` invoked from the BGProcessing
    /// task — which never fires for a user with Background-App-Refresh disabled
    /// (or a rarely-opened / low-power app), so it grew unbounded and risked the
    /// ≤100 ms cache-paint budget. This runs the age-sweep AND the hard
    /// row-count cap from a foreground entry point so the cache stays bounded
    /// independent of the BGTask. Throttled to once an hour and dispatched
    /// `.detached(.utility)` so it never touches the foreground hot path.
    @MainActor
    func sweepSWRCacheOnForeground(force: Bool = false) {
        guard swrCacheSweepThrottle.shouldRun(force: force) else { return }
        let coordinator = swr
        Task.detached(priority: .utility) {
            let dropped = await coordinator.foregroundMaintenanceSweep()
            if dropped > 0 {
                // Pure row count — operator-grade, no PII.
                // swiftlint:disable:next hllog_public_privacy_interpolation
                HLLog.cache.info("Foreground SWR cache sweep — dropped=\(dropped, privacy: .public)")
            }
        }
    }

    /// Reload the server module map + recompute the cycle gate against it.
    /// Fail-open inside `ModuleGate.load()` (a network failure leaves the
    /// last-known map / all-on default in place).
    @MainActor
    private func refreshModuleGate() async {
        await moduleGate.load()
        cycleGate.refresh()
    }

    /// Refresh the Coach unread signal. Gated on the `coach` module
    /// (off → the store clears any stale dot, no call) and the cheap GET
    /// fail-quiets on a network error, so the same coalesced foreground path
    /// drives it. `online: true` lets the store attempt the request; an offline
    /// foreground just logs + keeps the last-known dot (matching the flags
    /// refresh, which also doesn't pre-probe reachability).
    @MainActor
    private func refreshCoachNudge() async {
        await coachNudgeStore.refresh(
            coachEnabled: moduleGate.isEnabled(.coach),
            online: true
        )
    }

    /// Coarse foreground throttle gate for the three "cheap but
    /// unconditional" members (HK-readiness refresh, App-Badge recompute,
    /// mood-reminder re-arm). `RootView` consults this once per `.active` so a
    /// rapid app-switcher bounce is a no-op; a genuine re-foreground after the
    /// window runs them. `force` is reserved for an explicit re-foreground after
    /// a real pause (kept symmetrical with the other throttle entry points).
    @MainActor
    func shouldRunForegroundCheapMembers(force: Bool = false) -> Bool {
        foregroundCheapThrottle.shouldRun(force: force)
    }

    /// **Read the gate, and remember what the stamp was.**
    ///
    /// Identical to ``shouldRunForegroundCheapMembers(force:)`` in every
    /// observable way — one read, one stamp, the six members stay atomic per
    /// window — plus the stamp it replaced, so a pass that turns out to have
    /// spent nothing can hand the window back. Keeping the stamp AT BUILD TIME
    /// is deliberate: two foregrounds a few milliseconds apart must not both be
    /// admitted, and only a synchronous read-and-stamp can promise that.
    @MainActor
    func beginForegroundCheapMembers(force: Bool = false) -> (runs: Bool, previousStamp: Date?) {
        let previous = foregroundCheapThrottle.lastRunAt
        return (foregroundCheapThrottle.shouldRun(force: force), previous)
    }

    /// **Give the window back to whoever will spend it.**
    ///
    /// Called once, from the pass's own settle hook, when the report shows that
    /// no throttled member reached a terminal outcome. A completed pass never
    /// reaches here and its stamp stands exactly as it does today.
    @MainActor
    func restoreForegroundCheapThrottle(to stamp: Date?) {
        foregroundCheapThrottle.restore(stamp)
    }

    /// Probe-gated foreground outbox re-drain.
    ///
    /// The replay loop is edge-triggered on an `NWPath` `false→true` transition
    /// that also passes `confirmedReachable()` (battery-safe, no polling). The
    /// gap: if the network came up *while backgrounded* (no fresh edge) and the
    /// last edge saw `confirmedReachable() == false` (captive portal / failing
    /// server), the outbox can stall with no re-drain until the next interface
    /// flip. This adds a single foreground `runOnce()` **gated on a confirmed
    /// reachability probe** — so it stays a probe, never a timer/poll. A
    /// foreground on a network that is genuinely up drains once; an offline or
    /// captive foreground is a no-op (the probe fails closed).
    @MainActor
    func foregroundDrainOutboxIfReachable() async {
        guard await reachability.confirmedReachable() else { return }
        await outboxReplay.runOnce()
    }

    /// Wire the BGTask cache-sweep hook. Both SQLite caches grow
    /// monotonically for engaged users (`sweepOlderThan` was defined + tested
    /// but never invoked). The SWR snapshot cache keeps 30 days; the
    /// HK-daily-stats cache keeps 90 (server-state is authoritative beyond
    /// that). `swr` (SWRCoordinator) + the protocol-typed `dailyStats` are both
    /// `Sendable`, so they cross into the `@Sendable` hook by value. Best-
    /// effort: each passthrough swallows + logs its own errors so the BGTask
    /// never fails on cache maintenance.
    internal static func wireCacheSweepHook(
        backgroundSync: BackgroundSyncCoordinator,
        swr: SWRCoordinator,
        dailyStats: HealthKitDailyStatsSyncing?
    ) {
        backgroundSync.attachCacheSweepHook { [weak swr, weak dailyStats] in
            // Age-sweep AND the hard row-count cap, so a power user's
            // SQLite stays bounded even on the BGTask path.
            let swrDropped = await swr?.foregroundMaintenanceSweep() ?? 0
            let statsDropped = await dailyStats?.sweepCacheOlderThan(90 * 24 * 60 * 60, now: .now) ?? 0
            // Pure row counts — operator-grade, no PII.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.cache.info(
                "BGTask cache sweep — swr=\(swrDropped, privacy: .public) dailyStats=\(statsDropped, privacy: .public)"
            )
        }
    }

    /// **b181 W-B181 (DOUBLE-DOSE SAFETY)** — wire the BGTask med-reconcile hook.
    /// On every guaranteed-sync wakeup the coordinator force-revalidates the
    /// medications store so a dose taken on the WEB / a second device falls into
    /// the store even without an app foreground, driving the store's
    /// `onIntakesDidChange` chain (Live Activity end/refresh + med widget
    /// timeline reload). The store is `@MainActor`, so the `@Sendable` hook hops
    /// onto the main actor for the load; the weak capture means a torn-down
    /// container is a harmless no-op. Best-effort — a failed load is swallowed by
    /// the store (sets `error`, keeps last-known) and never fails the BGTask.
    internal static func wireMedicationReconcileHook(
        backgroundSync: BackgroundSyncCoordinator,
        medicationsStore: MedicationsStore,
        emergencyWallet: EmergencyWalletStore? = nil
    ) {
        backgroundSync.attachMedicationReconcileHook { [weak medicationsStore, weak emergencyWallet] in
            // Await the load INLINE on the main actor (no fire-and-forget Task)
            // so the BGTask does not call `setTaskCompleted` before the
            // reconcile lands — the whole point of the guaranteed-sync wakeup.
            await medicationsStore?.load(force: true)
            // 1.7: the wake may end right after; the answer must be on disk
            // so the next cold start paints it, not the row from before.
            await medicationsStore?.persistPendingCacheWrites()
            // #188 (3/5): the load's intake change suspended today's critical
            // alarm of a dose taken elsewhere; let it reach AlarmKit before
            // the wake may end.
            await AppContainer.criticalAlarmReconcilesSettled()
            // #193: after the sync, the emergency card pass follows a
            // change made on the web (the second path next to Wallet's own
            // web service push).
            await emergencyWallet?.refresh()
        }
    }

    /// Wire the BGTask
    /// mood-reminder re-arm hook. On every guaranteed-sync wakeup the
    /// coordinator re-runs `NotificationService.reconcileMoodReminder` with the
    /// live toggle + "logged today?" signal + the chosen hour, so the local
    /// evening mood reminder is re-armed even when the app is never foregrounded.
    /// Without this the non-repeating `mood-reminder-local` trigger fired once
    /// and then went silent until the next app-open (`scenePhase .active`). The
    /// stores are `@MainActor`, so the `@Sendable` hook hops onto the main actor
    /// for the read + re-arm; the weak captures make a torn-down container a
    /// harmless no-op. Best-effort — `reconcileMoodReminder` never throws and a
    /// hiccup must not fail the BGTask.
    internal static func wireMoodReminderBackgroundRearm(
        backgroundSync: BackgroundSyncCoordinator,
        moodStore: MoodStore,
        notifications: NotificationService,
        settingsStore: SettingsStore
    ) {
        backgroundSync.attachMoodReconcileHook { [weak moodStore, weak notifications, weak settingsStore] in
            // Hop to the main actor and AWAIT the re-arm inline so the BGTask
            // does not call `setTaskCompleted` before the pending mood request
            // is enqueued — the same guaranteed-sync contract the med hook uses.
            await Self.reconcileMoodReminderForBackground(
                moodStore: moodStore,
                notifications: notifications,
                settingsStore: settingsStore
            )
        }
    }

    /// `@MainActor` helper for ``wireMoodReminderBackgroundRearm`` so the weak
    /// stores can be read + the re-arm awaited on the main actor without a
    /// `MainActor.run` closure straddling the `@Sendable` hook boundary.
    @MainActor
    private static func reconcileMoodReminderForBackground(
        moodStore: MoodStore?,
        notifications: NotificationService?,
        settingsStore: SettingsStore?
    ) async {
        // Repeating trigger; the "logged today" suppression is a
        // foreground `willPresent` concern, so `moodStore` is only liveness-
        // checked here, not read for a re-arm input.
        guard moodStore != nil, let notifications, let settingsStore else { return }
        let enabled = settingsStore.profile?.moodReminderEnabled
        await notifications.reconcileMoodReminder(
            enabled: enabled,
            hour: MoodReminderPrefStore.hour()
        )
    }
}
