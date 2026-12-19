import Foundation

// The composition half of the orchestrator.
//
// `HealthSyncOrchestrator` deliberately knows nothing about this app: it takes
// twelve `Sendable` closures and returns twelve named results. This file is the
// only place where those closures become HealthKit work, and the only place
// where "which account is this for" is asked on their behalf.
//
// It installs behind `AppOwnedHealthCollection`, the seam Plan 07-03 built for
// exactly this. Every existing pull trigger — the BGProcessing wake, the
// BGAppRefresh wake, the foreground revalidate, the manual "Jetzt syncen" and
// the silent push — already funnels through `SpeziCollectionTrigger`, so wiring
// the complete plan in edits no call site Plan 07-09 owns and adds no new direct
// trigger. What changes is what a trigger *reaches*: twelve named capabilities
// instead of the thirty-five sample types alone.
//
// Static and by-value, like `installAppOwnedHealthCollection`: every handle it
// takes is a `let` on the container and every one of them is `Sendable`, so the
// adapters need neither `self` nor an isolation hop to reach them.

extension AppContainer {
    /// Everything the twelve adapters need, in one value.
    ///
    /// A struct rather than eleven parameters because the alternative is a
    /// twelve-argument function that trips `function_parameter_count` and reads
    /// worse; the registry initializer is where the argument-per-capability
    /// discipline lives.
    struct HealthSyncCapabilityHandles: Sendable {
        let healthKit: (any AnyHealthKitWriter)?
        let ecgSync: (any EcgSyncing)?
        let dailyStats: (any HealthKitDailyStatsSyncing)?
        let hrBuckets: (any HealthKitHRBucketSyncing)?
        let nutrients: (any NutrientDailySyncing)?
        let medications: MedicationHealthSyncStore
        let moodRepo: MoodRepository
        let cycleRepo: CycleRepository
        /// The workout pass and the outbox drain are reached
        /// through the coordinator's own hooks rather than re-implemented here.
        /// Those hooks carry the authenticated-user resolution, the post-ingest
        /// revalidation and the reachability probe that
        /// `wireWorkoutBackgroundSync` / `wireOutboxBGDrainHook` own; a second,
        /// thinner call from the registry would have been the duplicate this
        /// plan exists to remove.
        let backgroundSync: BackgroundSyncCoordinator
        let keychain: KeychainStoring
        let sessionRegistry: AuthenticatedSessionLeaseRegistry
        /// MIRROR (1.5) — the one list request of the background server mirror.
        let measurementsRepo: MeasurementsRepository
        /// 1.7 (#180) — lab results from Health Records; `nil` where the
        /// app does not read Apple Health.
        var clinicalLabRecords: ClinicalLabRecordImporter?
        /// 1.50 (#208) — meals from Apple Health; `nil` where the app
        /// does not read Apple Health.
        var nutritionMeals: NutritionMealImporter?
        /// #6 — renews an access token past its expiry before a pass. The
        /// owner-leased HealthKit requests pin the bearer and never refresh
        /// on a 401 of their own, so a wake after the token's day would spend
        /// every page on it.
        var renewExpiredSession: (@Sendable () async -> Void)?
    }

    /// Collects the handles off the finished container and installs the pass.
    ///
    /// An instance method so `init` can call it as its last wiring step; every
    /// value it reads is an already-assigned `let`.
    @MainActor
    func installHealthSyncOrchestration() {
        let syncStateStore = serverStatsStores.syncState
        Self.installHealthSyncOrchestrator(
            handles: HealthSyncCapabilityHandles(
                healthKit: healthKit,
                ecgSync: ecgSync,
                dailyStats: healthKitDailyStatsSync,
                hrBuckets: healthKitHRBucketSync,
                nutrients: nutrientDailySync,
                medications: medicationHealthSyncStore,
                moodRepo: moodRepo,
                cycleRepo: cycleRepo,
                backgroundSync: backgroundSync,
                keychain: keychain,
                sessionRegistry: authenticatedSessionRegistry,
                measurementsRepo: measurementsRepo,
                clinicalLabRecords: clinicalLabRecordsStore.importer,
                nutritionMeals: nutritionMealImporter,
                renewExpiredSession: { [keychain, refreshCoordinator] in
                    let stored = keychain.getString(forKey: KeychainKey.accessTokenExpiresAt)
                    guard OutboxReplaySessionGate.isExpired(stored, now: Date()) else { return }
                    _ = await refreshCoordinator.attemptRefresh()
                }
            ),
            report: { pass in
                await Self.publishHealthSyncPass(pass, to: syncStateStore)
            }
        )
    }

    /// Builds the capability registry from the live services and installs one
    /// bounded orchestrated pass per trigger.
    @MainActor
    static func installHealthSyncOrchestrator(
        handles: HealthSyncCapabilityHandles,
        report: @escaping @Sendable (HealthSyncPassResult) async -> Void
    ) {
        let orchestrator = HealthSyncOrchestrator(
            registry: makeHealthSyncCapabilityRegistry(handles: handles),
            report: report
        )
        #if canImport(HealthKit) && canImport(SpeziHealthKit)
            let renewExpiredSession = handles.renewExpiredSession
            AppOwnedHealthCollection.install { trigger, observedSource, isExpired in
                await renewExpiredSession?()
                let pass = await orchestrator.run(
                    trigger,
                    observedSource: observedSource,
                    isExpired: isExpired
                )
                return pass.results.map(\.capability)
            }
        #else
            // No HealthKit in this configuration: the registry still names every
            // capability `unsupported`, and nothing installs a pass.
            _ = orchestrator
        #endif
    }

    /// The twelve adapters. Every argument is labelled, so a new
    /// `HealthSyncCapability` breaks this function until someone decides what it
    /// means here — which is the entire point of the registry being a compiler
    /// problem rather than a review problem.
    static func makeHealthSyncCapabilityRegistry(
        handles: HealthSyncCapabilityHandles
    ) -> HealthSyncCapabilityRegistry {
        let admission = HealthSyncImporterAdmission.keychainBound(
            keychain: handles.keychain,
            registry: handles.sessionRegistry
        )
        let keychain = handles.keychain
        let owner: @Sendable () -> String? = { keychain.getString(forKey: KeychainKey.userID) }

        return HealthSyncCapabilityRegistry(
            speziSampleCollection: { context in
                #if canImport(HealthKit) && canImport(SpeziHealthKit)
                    return await runSampleCollectionThenHourlyBackfill(context, hourly: handles.dailyStats)
                #else
                    return .unsupported(.speziSampleCollection)
                #endif
            },
            workoutImport: { context in
                await runWorkoutImport(handles.backgroundSync, context: context)
            },
            ecgUpload: { _ in
                // Deliberately not admission-annotated. Plan 07-06 kept the ECG
                // admission additive so ECG delivery survives an inert session
                // registry under the Phase-06 bearer capture; annotating it
                // `notAdmitted` would report a refusal that is not happening.
                guard let sync = handles.ecgSync else { return .disabled(.ecgUpload) }
                await sync.triggerEcgSync()
                return .ran(.ecgUpload)
            },
            dailyStatistics: { context in
                await admitted(.dailyStatistics, admission) {
                    await runDailyStatistics(handles.dailyStats, keychain: keychain, context: context)
                }
            },
            heartRateBuckets: { context in
                guard let sync = handles.hrBuckets else { return .unsupported(.heartRateBuckets) }
                // The window reaches the sweep: when it closes, the sweep is abandoned and its query stopped.
                await sync.triggerHRBucketSync(lookbackHours: context.budget.incrementalOnly ? 6 : 48, isExpired: context.isExpired)
                return .ran(.heartRateBuckets)
            },
            nutrientDailyTotals: { _ in
                guard let sync = handles.nutrients else { return .disabled(.nutrientDailyTotals) }
                await sync.triggerNutrientSync()
                return .ran(.nutrientDailyTotals)
            },
            moodStateOfMindImport: { _ in
                await admitted(.moodStateOfMindImport, admission) {
                    guard let writer = handles.healthKit else { return .unsupported(.moodStateOfMindImport) }
                    await writer.refreshMoodImport(repo: handles.moodRepo, userID: owner())
                    return .ran(.moodStateOfMindImport)
                }
            },
            appleMedicationImport: { context in
                // A short wake (AppRefresh, silent push) runs the same
                // sweep with a one-chunk dose budget; the rest stays pending.
                await admitted(.appleMedicationImport, admission) {
                    await handles.medications.triggerSyncIfEnabled(incrementalOnly: context.budget.incrementalOnly)
                    return .ran(.appleMedicationImport)
                }
            },
            cycleImport: { _ in
                await admitted(.cycleImport, admission) {
                    guard let writer = handles.healthKit else { return .unsupported(.cycleImport) }
                    let outcome = await writer.refreshCycleImport(repo: handles.cycleRepo, userID: owner())
                    return HealthSyncCapabilityResult(capability: .cycleImport, disposition: outcome.disposition)
                }
            },
            heartHealthEvents: { _ in
                await admitted(.heartHealthEvents, admission) {
                    guard let writer = handles.healthKit else { return .unsupported(.heartHealthEvents) }
                    let outcome = await writer.refreshEventImport(userID: owner())
                    return HealthSyncCapabilityResult(
                        capability: .heartHealthEvents,
                        disposition: outcome.disposition
                    )
                }
            },
            outboxDrain: { _ in
                // The coordinator's probe-gated drain, which is itself the
                // reachability-gated `OutboxReplayService.runOnce()` that
                // `wireOutboxBGDrainHook` installs. `false` means no drain is
                // wired at all; a wake on a captive-portal Wi-Fi is not a failed
                // drain either way — the rows are intact and the next reachable
                // moment replays them.
                let didDrain = await handles.backgroundSync.runOutboxDrain()
                return didDrain
                    ? .ran(.outboxDrain)
                    : HealthSyncCapabilityResult(capability: .outboxDrain, disposition: .deferred)
            },
            serverMirror: { context in
                await ServerMirrorBackgroundPass.run(context, environment: serverMirrorEnvironment(handles))
            },
            clinicalLabRecords: { context in
                await admitted(.clinicalLabRecords, admission) {
                    await runClinicalLabRecords(handles.clinicalLabRecords, context: context)
                }
            },
            nutritionMeals: { context in
                await admitted(.nutritionMeals, admission) {
                    await runNutritionMeals(handles.nutritionMeals, context: context)
                }
            }
        )
    }

    /// The `clinicalLabRecords` capability for one pass (#180). A short
    /// wake would read one page; lab results arrive rarely.
    static func runClinicalLabRecords(
        _ importer: ClinicalLabRecordImporter?,
        context: HealthSyncRunContext
    ) async -> HealthSyncCapabilityResult {
        guard let importer else { return .unsupported(.clinicalLabRecords) }
        let pages = context.budget.incrementalOnly ? 1 : ClinicalLabRecordImporter.pagesPerPass
        return await importer.sync(pages: pages).capabilityResult(.clinicalLabRecords)
    }

    /// The `nutritionMeals` capability for one pass (#208). Not in the
    /// short wakes' plan; a manual or foreground pass reads up to five pages
    /// per anchor.
    static func runNutritionMeals(
        _ importer: NutritionMealImporter?,
        context: HealthSyncRunContext
    ) async -> HealthSyncCapabilityResult {
        guard let importer else { return .unsupported(.nutritionMeals) }
        let pages = context.budget.incrementalOnly ? 1 : NutritionMealImporter.pagesPerPass
        return await importer.sync(pages: pages).capabilityResult(.nutritionMeals)
    }

    /// The `workoutImport` capability for one pass. Through the coordinator's
    /// own hook, so the authenticated-user resolution and the post-ingest
    /// workout-list revalidation that `wireWorkoutBackgroundSync` owns still
    /// apply — and so the `WorkoutSyncDiagnosticContext` provenance still names
    /// the wake. (MIRROR (1.5) moved it out of the registry body unchanged, to
    /// make room for the server mirror.)
    private static func runWorkoutImport(
        _ backgroundSync: BackgroundSyncCoordinator,
        context: HealthSyncRunContext
    ) async -> HealthSyncCapabilityResult {
        let mode: WorkoutSyncPassMode = context.budget.incrementalOnly ? .incrementalOnly : .processing
        let didWork = await backgroundSync.runWorkoutSync(mode: mode, source: workoutSource(for: context.trigger))
        // `false` means "no authenticated user, no wired importer, or an
        // incremental wake with no anchor yet": nothing was lost and nothing was
        // proven, which is what `deferred` says.
        return didWork
            ? .ran(.workoutImport)
            : HealthSyncCapabilityResult(capability: .workoutImport, disposition: .deferred)
    }

    /// What the background server mirror reads:
    /// the measurement list as its source, the HealthKit service as its bounded
    /// writer, the remembered server version and the account the session
    /// registry admits right now.
    static func serverMirrorEnvironment(_ handles: HealthSyncCapabilityHandles) -> ServerMirrorBackgroundPass.Environment {
        let repo = handles.measurementsRepo
        let keychain = handles.keychain
        let registry = handles.sessionRegistry
        return ServerMirrorBackgroundPass.Environment(
            source: repo,
            writer: handles.healthKit as? any BoundedServerMirrorWriting,
            serverIsNewEnough: { KnownServerVersion.isAtLeast(ServerMirrorBackgroundPass.minimumServerVersion) },
            lease: {
                guard let owner = keychain.getString(forKey: KeychainKey.userID) else { return nil }
                return registry.capture(ownerID: owner)
            }
        )
    }

    /// The `dailyStatistics` capability for one pass.
    ///
    /// A short wake (AppRefresh, silent push) reads today and yesterday
    /// (`lookbackDays: 1`). Every other pass carries the v0.7.0 W-STEPS Layer-2
    /// one-shot the removed anchor-sweep hook used to own: the first
    /// non-incremental sweep after onboarding honours the operator-chosen
    /// backfill window (`.allTime` → ~10y) so "Schritte alle Daten" has
    /// historical day-rows on day one; every later sweep is the cheap 7-day
    /// catch-up. V1 moved it out of the registry so a test can run the
    /// production adapter.
    static func runDailyStatistics(
        _ sync: (any HealthKitDailyStatsSyncing)?,
        keychain: KeychainStoring,
        context: HealthSyncRunContext
    ) async -> HealthSyncCapabilityResult {
        guard let sync else { return .unsupported(.dailyStatistics) }
        let lookback = context.budget.incrementalOnly
            ? 1
            : dailyStatsLookbackForNextSweep(keychain: keychain)
        let completed = await sync.triggerDailyStatsSync(lookbackDays: lookback)
        // Burn the one-shot flag ONLY after the sync returns;
        // Build 273 — and only if it COMPLETED. A held or killed sweep
        // returned Void before, and the flag was burnt anyway.
        let sharedBackfillPending = lookback > incrementalLookbackDays
        if shouldBurnDailyStatsAllTimeBackfill(
            incrementalOnly: context.budget.incrementalOnly, completed: completed
        ) {
            markDailyStatsAllTimeBackfillCompleted(keychain: keychain)
        }
        if !context.budget.incrementalOnly {
            await runLateDailyStatsBackfills(
                sync,
                keychain: keychain,
                sharedBackfillRan: sharedBackfillPending && completed
            )
        }
        return .ran(.dailyStatistics)
    }

    /// The diagnostics provenance a workout pass carries, per wake.
    ///
    /// Named rather than defaulted: `HKSyncDiagnostics` reports which wake
    /// delivered a workout, and "manual" for a BGProcessing grant would make the
    /// background-delivery evidence unreadable.
    private static func workoutSource(for trigger: HealthSyncTrigger) -> WorkoutSyncSource {
        switch trigger {
        case .processing: .processing
        case .appRefresh: .appRefresh
        case .silentPush: .push
        case .observer: .observer
        case .manual: .manual
        case .coldActivation, .postAuthentication, .foreground, .accountTeardown: .foreground
        }
    }

    /// Publishes one finished pass to the canonical sync-status store.
    ///
    /// Deliberately not a new banner or spinner: the app already has one place
    /// that answers "what is the state of syncing", and a second one would be a
    /// second thing to keep true.
    @MainActor
    static func publishHealthSyncPass(_ pass: HealthSyncPassResult, to store: SyncStateStore) {
        let snapshot = pass.publicSnapshot
        store.noteHealthSyncPass(snapshot)
        HKSyncDiagnostics.shared.recordHealthSyncPass(snapshot)
        // Every interpolated value is a fixed enum case name or a count — no
        // sample, value, identifier, or account. `.public` is correct here.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.healthKit.info(
            """
            HK-SYNC pass \(snapshot.trigger, privacy: .public) — \
            complete=\(snapshot.isComplete, privacy: .public) \
            held=\(snapshot.heldItemCount, privacy: .public) \
            omitted=\(snapshot.omittedCapabilities.count, privacy: .public) \
            notAdmitted=\(snapshot.capabilitiesRefusedForMissingAdmission.count, privacy: .public)
            """
        )
    }

    /// Runs a capability and tells the truth about admission.
    ///
    /// The body runs either way — every admission-gated importer already refuses
    /// on its own and refusing twice would change nothing about what the app
    /// does. What this adds is the *word*: when the account could not be admitted
    /// and the capability did not nevertheless succeed, the result carries
    /// `notAdmitted` instead of the indistinguishable "ran, nothing to do".
    ///
    /// That distinction is not theoretical. Nothing in production activates
    /// `authenticatedSessionRegistry` today (see
    /// ``HealthSyncCompositionPlan/installedActivatesSessionRegistry``),
    /// so on a device every admission-gated capability here refuses — and before
    /// this annotation existed, the pass looked exactly like a quiet success.
    private static func admitted(
        _ capability: HealthSyncCapability,
        _ admission: HealthSyncImporterAdmission,
        _ body: @Sendable () async -> HealthSyncCapabilityResult
    ) async -> HealthSyncCapabilityResult {
        let refusal = admission.refusal(for: capability.source)
        let result = await body()
        guard let refusal, result.disposition != .succeeded, result.disposition != .unsupported else {
            return result
        }
        return .refused(capability, refusal)
    }
}
