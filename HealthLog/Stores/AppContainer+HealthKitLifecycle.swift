import Foundation

/// AppContainer HealthKit lifecycle hooks (background activation, daily-stats
/// foreground refresh, environment reload, backfill-window persistence).
/// Extracted from `AppContainer.swift` (file_length discipline — pure move,
/// no behaviour change).
@MainActor
public extension AppContainer {
    /// Factory — constructs the HK-batch uploader + BG-sync coordinator VERBATIM
    /// from the prior inline `init` block. The uploader gets its sliding-window
    /// throttle (60/min server cap); the coordinator's `BGTaskScheduler.register`
    /// runs synchronously here because it MUST complete inside
    /// `applicationDidFinishLaunchingWithOptions` (Apple requirement) — and
    /// `AppContainer.init` runs synchronously in the `HealthLogApp.init` path, so
    /// this factory is on that same tick. The HKService uploader / deletion-
    /// reconciler attach is detached (the actor hop needs an async context).
    static func makeHealthKitInfra(
        apiClient: APIClient,
        healthKit: AnyHealthKitWriter?,
        measurementsRepo: MeasurementsRepository,
        keychain: KeychainStoring,
        registersHealthKitTask: Bool = true
    ) -> (uploader: MeasurementBatchUploader, backgroundSync: BackgroundSyncCoordinator) {
        // HK-Batch-Uploader inkl. Sliding-Window-Throttle (60/min Server-Cap).
        let uploader = MeasurementBatchUploader(
            api: apiClient,
            throttle: BatchSyncThrottle(),
            authenticationSnapshot: {
                MeasurementUploadAuthenticationSnapshot(
                    ownerUserID: keychain.getString(forKey: KeychainKey.userID),
                    bearerToken: keychain.getString(forKey: KeychainKey.authToken)
                )
            }
        )
        // HKService bekommt seinen Uploader nach Construction injiziert — siehe
        // Doc-Comment in `HealthKitService.uploader`. Detached, weil der Hop über
        // den Actor in einem async-Context laufen muss; AppContainer.init ist sync.
        if let healthKit {
            Task.detached { [measurementsRepo] in
                await healthKit.attachUploader(uploader)
                await healthKit.attachDeletionReconciler(measurementsRepo)
            }
        }
        // BG-Sync-Coordinator + Handler sofort registrieren — `BGTaskScheduler.register`
        // muss VOR `applicationDidFinishLaunching` returnt aufgerufen werden, sonst
        // weckt das System uns nicht mehr auf.
        let bgSync = BackgroundSyncCoordinator(healthKit: healthKit, registersHealthKitTask: registersHealthKitTask)
        bgSync.registerBGTaskHandler()
        return (uploader, bgSync)
    }

    /// **The one sink a delivered HealthKit measurement batch stamps
    /// "Last synced" through.**
    ///
    /// Fenced twice, because the upload that reports success may have started
    /// under an account that is gone by the time the answer arrives:
    ///
    /// 1. the batch's lease owner must still hold the current generation of the
    ///    session registry — `invalidate()` runs at the commitment point of every
    ///    terminal path (logout, terminal 401, deletion, server switch), before
    ///    any wipe, and an account switch moves the generation;
    /// 2. the readiness store stamps only when that owner is the Keychain's
    ///    current user (`noteSuccessfulSync(at:ownerUserID:)`).
    ///
    /// A batch without an owner (an uploader without a lease source, which the
    /// composition root never builds) stamps nothing.
    internal nonisolated static func makeMeasurementSyncStamp(
        readiness: HKReadinessStore,
        registry: AuthenticatedSessionLeaseRegistry
    ) -> MeasurementBatchUploader.SuccessNotifier {
        { syncedAt, ownerUserID in
            guard let ownerUserID, let lease = registry.capture(ownerID: ownerUserID) else { return }
            await MainActor.run {
                guard lease.isCurrent else { return }
                readiness.noteSuccessfulSync(at: syncedAt, ownerUserID: ownerUserID)
            }
        }
    }

    /// Everything an accepted HealthKit batch sets off: the "Last synced"
    /// stamp, then the drop of today's derived score rows (wo-173), so the
    /// Insights tiles read the scores the upload made possible. The drop is a
    /// no-op while no such row is stored.
    internal nonisolated static func makeHealthKitDeliverySink(
        syncStamp: @escaping MeasurementBatchUploader.SuccessNotifier,
        derivedMetrics: DerivedMetricsRepository
    ) -> MeasurementBatchUploader.SuccessNotifier {
        { syncedAt, ownerUserID in
            await syncStamp(syncedAt, ownerUserID)
            await derivedMetrics.invalidateToday(DerivedInsightsStore.surfacedMetrics)
        }
    }

    /// Aktiviert HK-Background-Deliveries + BG-Sync-Schedule und fährt danach
    /// **einen** benannten Pass. Idempotent. Darf nur NACH erfolgreichem
    /// `requestAuthorization` aufgerufen werden — sonst lehnt HealthKit ab.
    /// Aufrufer:
    /// - Onboarding `HealthKitPermissionStep` direkt nach gewährter Zustimmung
    ///   (`postAuthentication`).
    /// - `RootView` beim Foreground-Bootstrap für User, die schon onboarded sind
    ///   (`coldActivation`).
    ///
    /// **Der Trigger kommt vom Aufrufer.** Vorher fuhr
    /// `activateHealthKitBackgroundDeliveries` selbst einen `.foreground`-Pass
    /// plus einen detached Aggregat-Sweep: ein Pass unter falschem Namen und ein
    /// zweites Fan-out daneben. Beide Aufrufer sind etwas anderes als ein
    /// Foreground-Tick, und beide sagen es jetzt.
    ///
    /// Der Pass läuft **detached best-effort**: die Verbindungsfläche (Onboarding
    /// + Settings) darf nicht auf einem All-Time-Backfill hängen — das ist die
    /// v0.14.1-Regel, die der frühere detached Sweep trug. Der garantierte
    /// BGProcessing-Wake ist der Recovery-Pfad, falls iOS diesen Task suspendiert.
    ///
    /// Internal rather than `public`: `HealthSyncTrigger` is module-internal, and
    /// naming the trigger is the whole point of the parameter.
    internal func activateHealthKitBackground(for trigger: HealthSyncTrigger) async {
        await backgroundSync.activateHealthKitBackgroundDeliveries()
        // Through the same coalescing runner as the foreground pass, so a
        // cold launch does not run its first pass and the first foreground pass
        // over the same cursors at once; the later one trails.
        await DetachedHealthSyncRunner.shared.request(trigger) { [weak self] trigger, isExpired in
            await self?.runHealthSyncPass(trigger, isExpired: isExpired)
        }
    }

    /// Foreground-Refresh fuer den HK-STATS-Pfad. Lightweight gegenueber
    /// `activateHealthKitBackground()` — laeuft nur den Daily-Stats-Sync,
    /// nicht die volle BG-Delivery-Reaktivierung (kein
    /// `enableBackgroundDelivery`, kein `scheduleNextBGSync`). Idempotent:
    /// `HKStatisticsCollectionQuery` ist billig (system-cached Aggregate)
    /// und der Server idempotiert per `externalId="stats:<id>:<YYYY-MM-DD>"`
    /// (POST → `duplicate`-no-op wenn der Wert unveraendert ist).
    ///
    /// Behebt operator-reported Regression: nach einem Walk
    /// zeigt das Schritte-Tile nur die Schritte vom letzten BGTask-Wakeup
    /// (typischerweise Stunden alt), nicht den aktuellen Tagestotal. Der
    /// einzige Pfad der heute auf dem Server landet ist
    /// `triggerDailyStatsSync` — und der lief vorher nur einmal pro
    /// App-Lifecycle (`didActivateHKBackground`-Guard in RootView) plus
    /// den 15-min-gedrosselten BGTask. Mit diesem Hook auf jedem
    /// `scenePhase == .active` sieht die Tile den frischen Tagestotal.
    ///
    /// **lookbackDays: 1** — Default reicht fuer "heute" (HK-Statistics-
    /// Anchor wird vom Coordinator auf User-TZ-Tagesanfang gerundet, der
    /// 1-Tag-Lookback deckt also den ganzen heutigen Tag ab). Der grosse
    /// Backfill von 7 Tagen passiert weiterhin nur beim BG-Activate +
    /// BGTask, damit ein Foreground-Wechsel nicht jeden Type-Sync 7x
    /// triggert.
    /// - Parameter force: when `true`, bypasses the foreground self-throttle
    ///   (W8-A1). Pull-to-refresh passes `true`; the two scenePhase observers
    ///   pass `false` (default) so a foreground bounce runs the sync at most
    ///   once per `dailyStatsForegroundThrottle`, even though both observers
    ///   may call this on the same `.active` transition.
    /// **This is the `foreground` route, and it is one
    /// pass.**
    ///
    /// It used to be a hand-written fan-out: daily statistics, HR buckets,
    /// nutrients, ECG and the Apple-medication mirror, each called directly, on
    /// the same tick that `SpeziCollectionTrigger.trigger(source: .foreground)`
    /// already ran a complete orchestrated pass containing all five. Every
    /// duplicated call was idempotent and every one was still a second HealthKit
    /// read and a second POST. The list is also what made "sync everything" a
    /// different set per call site — this method never reached Mood, cycle, heart
    /// events, workouts or the outbox, and nobody could see that from here.
    ///
    /// What stays is the one thing the pass does not do: the live HK-direct read
    /// that feeds the Schritte tile's today number. That is a local UI read, not
    /// a sync capability, and it has no server leg at all.
    ///
    /// The pass runs in ``DetachedHealthSyncRunner``, not in the
    /// caller's task. The foreground step returns as soon as it is queued, so
    /// the 250 ms deadline can no longer cancel the day totals, the pulse
    /// buckets or the sample collection (#66, HealthLog#1173). A forced call
    /// (pull to refresh) still waits for it, because the person is watching.
    func refreshHealthKitDailyStatsForToday(force: Bool = false) async {
        // Coalesce the double foreground fan-out. A non-forced call
        // inside the throttle window is suppressed; a forced run (pull-to-
        // refresh) always runs and re-arms the window.
        guard dailyStatsForegroundThrottle.shouldRun(force: force) else { return }
        // The pass runs detached; the invalidations of a pass a load asked for
        // (the pre-load of a cumulative chart) still count as that load's own
        // (`DataChangeEpoch.ownBumps`, bughunt #23).
        let owner = DataChangeEpoch.ownBumps
        await Self.requestForegroundPass(runner: .shared, force: force) { [weak self] trigger, isExpired in
            await DataChangeEpoch.$ownBumps.withValue(owner) {
                await self?.runForegroundHealthSync(trigger, isExpired: isExpired)
            }
        }
    }

    /// SYNC-HR (1.5, #159 / HealthLog#1326) — the longest a pull to
    /// refresh waits for the pass before the dashboard reloads anyway.
    internal nonisolated static let pullToRefreshPassWait: Duration = .seconds(20)

    /// Queues the foreground pass; a forced call (pull to refresh) waits for
    /// it, but at most `wait`. Until 1.4.1 it waited without a limit, and a
    /// pass stuck on the pulse sweep kept the dashboard stores from ever
    /// reloading while the spinner still ended in a check mark. Returns
    /// whether the pass finished inside the wait (always `true` unforced).
    @discardableResult
    internal nonisolated static func requestForegroundPass(
        runner: DetachedHealthSyncRunner,
        force: Bool,
        wait: Duration = AppContainer.pullToRefreshPassWait,
        pass: @escaping DetachedHealthSyncRunner.Pass
    ) async -> Bool {
        let task = await runner.request(.foreground, pass: pass)
        guard force else { return true }
        if case .finished = await BoundedWait.value(of: task, limit: wait) { return true }
        HLLog.healthKit.notice("pull to refresh: pass still running, stores reload without it")
        return false
    }

    /// The detached body: the live step read and the orchestrated pass.
    private func runForegroundHealthSync(
        _ trigger: HealthSyncTrigger,
        isExpired: @escaping @Sendable () -> Bool
    ) async {
        // The HK-direct read is what actually feeds
        // the tile's today number; it runs concurrently with the pass, which
        // feeds the server rows every other consumer (insights, trends) reads.
        async let liveRefresh: Void = liveHealthKitTodayStore.refresh()
        async let pass: [HealthSyncCapability] = runHealthSyncPass(trigger, isExpired: isExpired)
        _ = await (liveRefresh, pass)
    }

    /// Re-reads the current server URL from Keychain + bundle defaults and
    /// propagates the new `AppEnvironment` to the APIClient. Idempotent —
    /// repeated calls with the same Keychain value are a no-op.
    ///
    /// **Called by onboarding's `ServerURLStep`** after the user confirms a
    /// custom server URL; subsequent login + auth requests then target the
    /// new host. The `URLSession` itself is not rebuilt — its config carries
    /// only User-Agent + Client-Type headers, which don't change with the URL.
    ///
    /// Note: this swap is safe pre-login only. For paired sessions the auth
    /// token + Cert-Pin SPKI hashes are bundle-pinned to the original host;
    /// flipping mid-session would invalidate both. Onboarding writes the URL
    /// before any 401 fires, so v0.4.1 stays inside the safe window.
    func reloadEnvironment() async {
        let resolved = AppEnvironment.resolve(keychain: keychain)
        // The cached "server materialises dose slots" verdict
        // describes the PREVIOUS host and says nothing about this one. Drop it
        // so the next `/api/version` probe re-decides; until that answers, the
        // gate falls back to its unknown-state default (no synthesis).
        medicationSlotGate.forget()
        // V4 and V1: the last-known server version (RMSSD collection and
        // `syncTrigger: manual`) belonged to the previous host.
        HealthKitServerTypeGate.forget()
        // The 1.49.0 medication capabilities (#191) were the previous
        // host's; the next `/api/auth/me` load records this one's.
        MedicationCapabilities.forget()
        // #303: the late / missed thresholds were the previous host's.
        MedicationReminderThresholds.forget()
        ResolvedSlotsRoute.forget()
        ServerFeatureKeys.forget()
        TreatmentSeriesCapability.forget()
        // The next foreground or sign-in reads the new host's features.
        ServerCapabilityFreshness.shared.forget()
        await adopt(resolved)
    }

    /// **The address the Keychain could not give when the process started.**
    ///
    /// iOS starts the app for a delivery or a background task also before the
    /// first unlock after a restart, when the Keychain is still sealed. The
    /// environment was resolved once and stayed without an address for the
    /// life of that process: every background request failed, and whoever
    /// opened the app was asked for the server address.
    ///
    /// The same server as before, only late, so nothing learned about it is
    /// forgotten. A no-op for every ordinary start.
    ///
    /// - Returns: whether the environment is readable now.
    @discardableResult
    func resolveSealedEnvironment() async -> Bool {
        guard environment.isAddressSealed else { return true }
        let resolved = AppEnvironment.resolve(keychain: keychain)
        guard !resolved.isAddressSealed else { return false }
        await adopt(resolved)
        return true
    }

    /// The resolved environment in the three places that hold it.
    private func adopt(_ resolved: AppEnvironment) async {
        environment = resolved
        // Die beobachtbare Adressfrage mitziehen. Erst dadurch schließt
        // sich das Adress-Gate in `RootView`, sobald der Nutzer seine Adresse
        // eingetragen hat, und öffnet es sich wieder, wenn sie fehlt.
        backendAvailability.setHasServerAddress(!resolved.lacksServerAddress)
        // APIClient is an actor; cross-actor hop required.
        if let apiClient = api as? APIClient {
            await apiClient.setEnvironment(resolved)
        }
    }

    /// Setzt das Initial-Backfill-Window fuer den ersten HK-Sync. Persistiert die
    /// Wahl in UserDefaults (per-User partitioniert) und propagiert die computed
    /// cutoff-Date an den HealthKitService — der nutzt sie als Predicate-Start im
    /// ersten AnchoredObjectQuery (sobald ein Anchor steht, wird die Predicate
    /// von HK ohnehin ignoriert).
    ///
    /// Aufruf-Ort: Onboarding `HealthKitPermissionStep`, BEVOR `requestAuthorization`
    /// auf den ersten ObserverQuery-Wakeup folgt.
    func setHealthKitBackfillWindow(_ window: HealthKitBackfillWindow) async {
        HealthKitBackfillWindowStore.persist(window, keychain: keychain)
        let cutoff = window.lowerBound()
        await healthKit?.setInitialBackfillCutoff(cutoff)
    }

    /// Re-Hydriert die Window-Wahl aus UserDefaults nach App-Start. Wird vom
    /// RootView beim Foreground-Bootstrap aufgerufen, damit ein bereits
    /// onboarded User mit dem damals gewaehlten Window weiter syncht.
    func restoreHealthKitBackfillWindow() async {
        guard let window = HealthKitBackfillWindowStore.load(keychain: keychain) else {
            // Pre-Onboarding oder Pre-A1H — kein Cutoff. HK macht Default
            // (alles seit `.distantPast`), aber das passiert nur wenn auch
            // kein Anchor existiert. Bestehende User mit Anchors sind eh nicht
            // betroffen.
            return
        }
        await healthKit?.setInitialBackfillCutoff(window.lowerBound())
    }
}
