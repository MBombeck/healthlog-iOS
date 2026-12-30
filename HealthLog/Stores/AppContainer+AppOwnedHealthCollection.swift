#if canImport(Spezi) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @_spi(APISupport) import Spezi
    import SpeziHealthKit

    // Composition for the app-owned sample collection.
    //
    // Kept in its own Spezi-scoped extension file for the same reason
    // `AppContainer+SpeziStandard.swift` exists: the `@_spi(APISupport)` Spezi
    // import that resolves the running `HealthLogStandard` should not leak into
    // `AppContainer.swift`.

    extension AppContainer {
        /// Builds the collector and installs it behind ``AppOwnedHealthCollection``.
        ///
        /// The admission is a closure, evaluated fresh on every trigger and every
        /// observer wake, and it is the only place an owner is chosen. It reads the
        /// signed-in user and the bearer paired with it, and fails closed when
        /// either is missing — so a signed-out process collects nothing rather than
        /// collecting under whoever signed in last.
        ///
        /// The cutoff is likewise a closure rather than a captured value: a user who
        /// changes the backfill window in onboarding must not be held to whatever
        /// was persisted when the container was built.
        static func installAppOwnedHealthCollection(
            keychain: KeychainStoring,
            registry: AuthenticatedSessionLeaseRegistry,
            uploader: MeasurementBatchUploader,
            skipRegister: HealthKitSkippedRowRegister = .shared,
            deliveryFollowUp: (@Sendable () async -> Void)? = nil,
            serverFreshness: (@Sendable () async -> [MetricFreshness]?)? = nil,
            directSources: (@Sendable () async -> HealthKitDirectSourceList?)? = nil
        ) {
            let admission: @Sendable () throws -> HealthSyncAuthenticatedLease = {
                let owner = keychain.getString(forKey: KeychainKey.userID) ?? ""
                return try HealthSyncAuthenticatedLease.admit(
                    from: registry,
                    ownerID: owner,
                    source: .speziSamples,
                    bearerProvider: { keychain.getString(forKey: KeychainKey.authToken) }
                )
            }
            let cutoff: @Sendable () -> Date = {
                // The window the authenticated user chose during onboarding. Before
                // that choice exists there is nothing to narrow to, so the first
                // walk sees the full on-device history rather than silently
                // dropping pre-install samples.
                HealthKitBackfillWindowStore.load(keychain: keychain)?.lowerBound() ?? .distantPast
            }

            let store = HKHealthStore()
            let cursors = DurableHealthCursorStore()
            let observer = HealthKitSampleChangeObserver(store: store)
            let coordinator = AppOwnedHealthCollectionCoordinator(
                collector: AnchoredHealthSampleCollector(
                    cursors: cursors,
                    query: HealthKitAnchoredPageSource(store: store),
                    consumer: SpeziStandardPageConsumer(),
                    observer: observer,
                    // The backwards history walk.
                    history: HealthKitHistoryPageSource(store: store),
                    // Not for the summed types: the statistics
                    // path sends them.
                    historyOwnedElsewhere: { typeIdentifier in
                        HealthSampleSplitPolicy.historyOwnedByStatistics(
                            typeIdentifier,
                            dailyStatsEnabled: true
                        )
                    },
                    deliveryFollowUp: deliveryFollowUp
                ),
                cursors: cursors,
                admission: admission,
                cutoff: cutoff,
                reoffer: Self.skippedRowReoffer(uploader: uploader, register: skipRegister),
                serverFreshness: serverFreshness,
                directSources: directSources
            )
            // Synchronously, so the launch registers the observers before it
            // ends. The same set the first pass observes.
            HealthObserverLaunchArming.install(
                register: { observer.register(AppOwnedHealthCollectionCoordinator.launchObservedTypeIdentifiers) },
                prepare: { await coordinator.armAtLaunch() }
            )
            Task { @MainActor in
                AppOwnedHealthCollection.installSampleCollection { await coordinator.run($0) }
                // The history state and "Sync
                // everything now", under the collection's own admission.
                AppOwnedHealthCollection.installHistory(
                    overview: { await coordinator.historyOverview() },
                    catchUp: { progress in await coordinator.runFullCatchUp(progress: progress) },
                    pauseReason: { start in await uploader.pauseReason(since: start) }
                )
                // Sync Diagnostics reads and resends the register only
                // under the same admission the collection uses.
                HealthKitSkippedRowAccess.install(
                    snapshot: {
                        guard let lease = try? admission() else { return nil }
                        return await HealthKitSkippedRowSnapshot(
                            rows: skipRegister.rows(ownerID: lease.ownerID),
                            overflow: skipRegister.overflowCount(ownerID: lease.ownerID)
                        )
                    },
                    resend: { await coordinator.resendSkipped() }
                )
            }
        }

        /// The re-offer bound to one admission: the upload carries the
        /// admission's own owner and bearer, and refuses when the uploader's
        /// credential belongs to anyone else.
        private static func skippedRowReoffer(
            uploader: MeasurementBatchUploader,
            register: HealthKitSkippedRowRegister
        ) -> @Sendable (HealthSyncAuthenticatedLease, Bool) async -> HealthKitSkippedRowReoffer.Summary {
            { lease, force in
                let reoffer = HealthKitSkippedRowReoffer(register: register) { entries in
                    try await lease.admitting {
                        let credential = try await uploader.captureAuthenticationLeaseIfConfigured()
                        if let credential, credential.ownerUserID != lease.ownerID {
                            throw HealthSyncLeaseRefusal.staleSession
                        }
                        return try await uploader.upload(entries, requiring: credential)
                    }
                }
                return await reoffer.run(
                    ownerID: lease.ownerID,
                    build: HealthKitSkipRegisterBuild.current,
                    force: force
                )
            }
        }
    }

    /// Routes a page to the running `HealthLogStandard`, which owns the one
    /// implementation of the anti-echo filter, the wire conversion, and the two
    /// upload gates.
    ///
    /// Resolving the Standard per page rather than capturing it keeps this
    /// composition free of a boot-order assumption: a page that arrives before the
    /// Spezi graph is up reports a refused outcome, which holds the cursor, instead
    /// of being silently dropped.
    struct SpeziStandardPageConsumer: HealthSamplePageConsuming {
        func consume(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncPageOutcome {
            guard let standard = await MainActor.run(body: { SpeziAppDelegate.spezi?.module(HealthLogStandard.self) }) else {
                HLLog.healthKit.info("HealthLogStandard not registered — page held")
                return HealthSyncPageOutcome(
                    postedCount: samples.count,
                    entries: [],
                    transportThrew: false,
                    durableRetryPersisted: false,
                    durableRetryFailed: false,
                    leaseIsCurrent: false,
                    wasCancelled: false
                )
            }
            return await standard.consume(samples, ofType: typeIdentifier, requiring: lease)
        }

        /// A history page, posted as `backfill`.
        func consumeHistory(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncPageOutcome {
            guard let standard = await MainActor.run(body: { SpeziAppDelegate.spezi?.module(HealthLogStandard.self) }) else {
                return await consume(samples, ofType: typeIdentifier, requiring: lease)
            }
            return await standard.consumeHistory(samples, ofType: typeIdentifier, requiring: lease)
        }
    }

    /// A page's deletions, to the running standard. Before the
    /// Spezi graph is up there is nowhere to send or keep them, so the page
    /// holds, exactly like its samples.
    extension SpeziStandardPageConsumer: HealthSampleDeletionConsuming {
        func consumeDeletions(
            _ externalIDs: [String],
            copiesOf serverIDs: [String],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncHoldReason? {
            guard let standard = await MainActor.run(body: { SpeziAppDelegate.spezi?.module(HealthLogStandard.self) }) else {
                return .leaseLost
            }
            return await standard.consumeDeletions(externalIDs, copiesOf: serverIDs, ofType: typeIdentifier, requiring: lease)
        }
    }
#endif
