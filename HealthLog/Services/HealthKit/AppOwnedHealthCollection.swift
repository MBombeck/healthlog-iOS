#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit

    // The cutover seam.
    //
    // The Spezi `CollectSamples` registrations that used to own server-bound sample
    // collection were removed in the same commit that added this file. That removal
    // is what "stops the old collectors": there is no longer any declaration for
    // SpeziHealthKit to arm, so nothing can race the app-owned path or advance an
    // installation-global anchor behind it.
    //
    // What starts instead is deliberately narrow. Every existing pull trigger —
    // the BGProcessing wake, the foreground revalidate, the manual "Jetzt syncen",
    // the silent push, and the post-authorization activation — already funnels
    // through `SpeziCollectionTrigger.trigger(source:)`. Routing the app-owned
    // collector through that one seam means the cutover introduces no new direct
    // trigger and touches no call site the orchestration plan owns.
    //
    // Two things must be true before the first query of a session, and both are
    // enforced here rather than hoped for:
    //
    //   * The authenticated account's migration state exists. Every server-bound
    //     partition quarantines the installation-global Spezi anchor and reports
    //     `replayingLegacy`; a partition without that state refuses to collect.
    //   * The 7/30/90/365-day cutoff that account chose during onboarding is
    //     resolved and passed in. The collector takes it as a parameter precisely
    //     so it cannot query before the choice is known.

    /// Process-wide handle on the app-owned sample collection.
    ///
    /// A single installed closure rather than a resolvable module: the composition
    /// root builds the collector once and installs it, and every trigger reaches it
    /// through the same call. Before installation — and while signed out — a
    /// trigger is a no-op, which is the correct fail-closed posture: there is no
    /// account to collect for.
    /// The seam now has two slots, and the reason is the
    /// difference between "collect the thirty-five sample types" and "run this
    /// trigger's plan".
    ///
    /// Wave 2 installed the sample-collection coordinator here and every pull
    /// trigger reached it. That was correct for the cutover and wrong as a
    /// definition of a pass: a manual sync that reaches only the sample types has
    /// silently omitted the cycle, heart-event, Mood, medication and ECG work,
    /// which is exactly the omission Wave 4 exists to close. So the sample
    /// coordinator keeps its own slot, and `install` now takes the orchestrated
    /// pass — which calls the sample slot as one capability among eleven.
    ///
    /// The fallback is deliberate and fail-safe in the right direction: a build
    /// or a test context that composes no orchestrator still collects samples
    /// exactly as it did before, rather than collecting nothing.
    @MainActor
    enum AppOwnedHealthCollection {
        /// One orchestrated pass. **Plan 07-09** widened the closure twice, and
        /// both arguments exist because a caller knows something the seam cannot
        /// infer: an observer wake knows *which* source signalled (so the pass
        /// resolves to that one capability instead of fanning out), and a
        /// background wake owns the `BGTask.expirationHandler` (so an
        /// about-to-be-terminated grant stops admitting and names the remainder
        /// `expired` rather than being killed mid-sweep).
        private static var installed: (
            @Sendable (HealthSyncTrigger, HealthSyncSource?, @escaping @Sendable () -> Bool) async
                -> [HealthSyncCapability]
        )?
        private static var installedSampleCollection:
            (@Sendable (HealthSyncTrigger) async -> HealthSyncCapabilityResult)?

        /// Whether the sample collection was installed (a device that reads no
        /// HealthKit never installs it).
        static var hasSampleCollection: Bool {
            installedSampleCollection != nil
        }

        #if DEBUG
            static func removeSampleCollectionForTesting() {
                installedSampleCollection = nil
            }
        #endif

        static var isInstalled: Bool {
            installed != nil || installedSampleCollection != nil
        }

        /// `true` once a trigger reaches the full capability plan rather than the
        /// sample types alone.
        static var isOrchestrated: Bool {
            installed != nil
        }

        /// Installs the one bounded pass a trigger runs.
        static func install(
            _ run: @escaping @Sendable (
                HealthSyncTrigger,
                HealthSyncSource?,
                @escaping @Sendable () -> Bool
            ) async -> [HealthSyncCapability]
        ) {
            installed = run
        }

        /// Installs the app-owned sample collection. Reached as the
        /// orchestrator's `speziSampleCollection` capability.
        static func installSampleCollection(
            _ run: @escaping @Sendable (HealthSyncTrigger) async -> HealthSyncCapabilityResult
        ) {
            installedSampleCollection = run
        }

        /// Runs the pass and answers with the capabilities it named.
        ///
        /// The return value is what lets a caller — the background coordinator in
        /// particular — report what a wake actually reached instead of logging
        /// that something happened.
        @discardableResult
        static func run(
            _ trigger: HealthSyncTrigger,
            observedSource: HealthSyncSource? = nil,
            isExpired: @escaping @Sendable () -> Bool = { false }
        ) async -> [HealthSyncCapability] {
            if let installed {
                return await installed(trigger, observedSource, isExpired)
            }
            let fallback = await runSampleCollection(trigger)
            return [fallback.capability]
        }

        /// A context with no installed collection says `unsupported` rather than
        /// returning quietly: "nothing collects samples here" is a fact the pass
        /// aggregate has to be able to state.
        static func runSampleCollection(_ trigger: HealthSyncTrigger) async -> HealthSyncCapabilityResult {
            guard let installedSampleCollection else {
                return .unsupported(.speziSampleCollection)
            }
            return await installedSampleCollection(trigger)
        }
    }

    /// Owns activation for one process: the account migration, the observer arming,
    /// and one bounded pass per trigger.
    actor AppOwnedHealthCollectionCoordinator {
        /// The registry identifiers that arm a change subscription. Exactly the set
        /// the removed `CollectSamples` declarations armed background delivery for
        /// (vital signs plus the R3 aggressive-cadence promotions); everything else
        /// is pull-only, which is the W2 battery posture unchanged.
        static var observedTypeIdentifiers: [String] {
            HealthLogSampleTypeRegistry.knownIdentifiers
                .filter { HealthKitBackgroundDeliveryPolicy.continuesInBackground(for: $0) }
                .sorted()
        }

        static var collectedTypeIdentifiers: [String] {
            HealthLogSampleTypeRegistry.knownIdentifiers.sorted()
        }

        /// The part of `identifiers` the configured server stores
        /// yet (``HealthKitServerTypeGate``). A server before v1.42 would
        /// answer RMSSD with `skipped(unmappable_identifier)`; instead the type
        /// is neither queried nor observed, its cursor stays where it is, and
        /// the first pass after the upgrade walks the backfill window like any
        /// new type. Nothing is parked and Sync Diagnostics stays quiet.
        static func serverCollectable(
            _ identifiers: [String],
            serverAccepts: (String) -> Bool = { HealthKitServerTypeGate.serverAccepts($0) }
        ) -> [String] {
            identifiers.filter(serverAccepts)
        }

        // Internal so the history surface (`AppOwnedHealthCollection+History.swift`)
        // runs under exactly the same admission, cutoff and cursors.
        let collector: AnchoredHealthSampleCollector
        let cursors: DurableHealthCursorStore
        let admission: @Sendable () throws -> HealthSyncAuthenticatedLease
        let cutoff: @Sendable () -> Date
        /// Offers the skip register's rows again (`force` = all rows, not
        /// only those this build has not offered). `nil` where no uploader is
        /// composed; the register then simply waits.
        private let reoffer: (@Sendable (HealthSyncAuthenticatedLease, Bool) async -> HealthKitSkippedRowReoffer.Summary)?
        /// Where ``HealthCollectionRotation`` keeps its offset.
        let defaultsProvider: @Sendable () -> UserDefaults
        /// The server's per-type freshness, asked once for the
        /// upgraded partitions that still wait for their replay floor. `nil`
        /// result = could not ask; `nil` closure = no server composed.
        let serverFreshness: (@Sendable () async -> [MetricFreshness]?)?
        /// #300: the apps connected directly. `nil` result = no answer.
        let directSources: (@Sendable () async -> HealthKitDirectSourceList?)?
        var directSourcesAsked: (ownerID: String, at: Date)?
        /// How long a pass waits for that answer.
        let directSourcesLimit: Duration

        /// Owners whose partitions have already been established in this process.
        /// The store refuses a repeated migration anyway; this only avoids walking
        /// thirty-five partitions on every trigger.
        private var migratedOwners: Set<String> = []
        private var observing = false

        init(
            collector: AnchoredHealthSampleCollector,
            cursors: DurableHealthCursorStore,
            admission: @escaping @Sendable () throws -> HealthSyncAuthenticatedLease,
            cutoff: @escaping @Sendable () -> Date,
            reoffer: (@Sendable (HealthSyncAuthenticatedLease, Bool) async -> HealthKitSkippedRowReoffer.Summary)? = nil,
            defaultsProvider: @escaping @Sendable () -> UserDefaults = { .standard },
            serverFreshness: (@Sendable () async -> [MetricFreshness]?)? = nil,
            directSources: (@Sendable () async -> HealthKitDirectSourceList?)? = nil,
            directSourcesLimit: Duration = .seconds(5)
        ) {
            self.collector = collector
            self.cursors = cursors
            self.admission = admission
            self.cutoff = cutoff
            self.reoffer = reoffer
            self.defaultsProvider = defaultsProvider
            self.serverFreshness = serverFreshness
            self.directSources = directSources
            self.directSourcesLimit = directSourcesLimit
        }

        /// One bounded pass for `trigger`, with a name for what it did.
        ///
        /// Signed out — or, as of Wave 3, whenever nothing has activated the
        /// authenticated-session registry — this returns without touching
        /// HealthKit: there is no owner to attribute a page to and no bearer to
        /// send it under. It used to return silently, which is precisely why a
        /// composition in which admission always fails could look healthy. The
        /// refusal is now a named `notAdmitted` result that the orchestrator
        /// aggregates and the diagnostics surface counts.
        @discardableResult
        func run(_ trigger: HealthSyncTrigger) async -> HealthSyncCapabilityResult {
            let lease: HealthSyncAuthenticatedLease
            do {
                lease = try admission()
            } catch let refusal as HealthSyncLeaseRefusal {
                return .refused(.speziSampleCollection, Self.failureClass(for: refusal))
            } catch {
                return .refused(.speziSampleCollection, .unknown)
            }
            let window = cutoff()

            await prepare(lease: lease, window: window)

            // A pass that runs out of time hands the start of the
            // next one to the first type it did not finish (HealthLog#1173).
            // Only the types this server can store take part.
            // The history leg keeps its own rotation, so a run cut
            // short by its time budget hands the next one to the type it did
            // not reach.
            let defaults = defaultsProvider()
            let collectable = Self.serverCollectable(Self.collectedTypeIdentifiers)
            await askDirectSources(collectable, trigger: trigger, lease: lease)
            let types = HealthCollectionRotation.ordered(collectable, defaults: defaults)
            let historyOrder = HealthCollectionRotation.ordered(
                collectable,
                defaults: defaults,
                key: HealthCollectionRotation.historyOffsetKey
            )
            let results = await collector.collect(
                typeIdentifiers: types,
                trigger: trigger,
                notBefore: window,
                requiring: lease,
                historyOrder: walkable(historyOrder, trigger: trigger, lease: lease),
                beforeHistory: replayFloorResolution(collectable, lease: lease)
            )
            HealthCollectionRotation.advance(
                finished: results.prefix { $0.disposition != .expired }.count,
                of: types.count,
                defaults: defaults
            )
            Self.advanceHistoryRotation(historyOrder, results: results, defaults: defaults)
            // Rows the server refused under an older build get one new
            // offer per build. After that first pass this is one register read.
            _ = await reoffer?(lease, false)
            await sendDirectGaps(collectable, trigger: trigger, lease: lease)
            // `ran`, not `succeeded`: the collector commits per type through the
            // shared cursor rule, and a page it held is still owed. Claiming
            // success here would be the overstatement this phase removes.
            return .ran(.speziSampleCollection)
        }

        /// Migration, the one-time resets and the observer arming: everything
        /// that must be true before the first query of a pass.
        func prepare(lease: HealthSyncAuthenticatedLease, window: Date) async {
            if !migratedOwners.contains(lease.ownerID) {
                await SpeziAnchorMigrator.migrateAccountCursors(
                    types: Self.collectedTypeIdentifiers,
                    store: cursors,
                    requiring: lease
                )
                migratedOwners.insert(lease.ownerID)
            }

            // Once per installation and account, after the migration has
            // established the partitions and before the first query reads them.
            // After the first run this is two marker reads per pass.
            await HealthKitPercentScaleCursorReset.apply(store: cursors, requiring: lease)
            // After "Daten zurücksetzen": every partition walks again. One
            // marker read per pass when none is armed.
            await HealthDataResetResync.apply(store: cursors, typeIdentifiers: Self.collectedTypeIdentifiers, requiring: lease)

            if !observing {
                observing = true
                await collector.startObserving(
                    Self.serverCollectable(Self.observedTypeIdentifiers),
                    notBefore: window,
                    before: { [weak self] in await self?.askBeforeDelivery(lease: $0) },
                    admitting: admission
                )
            }
        }

        /// Between the live streams and the history leg (the live leg
        /// establishes the split, so an upgrade's floor can be asked for in
        /// the same pass). `nil` where no server is composed.
        func replayFloorResolution(
            _ typeIdentifiers: [String],
            lease: HealthSyncAuthenticatedLease
        ) -> (@Sendable () async -> Void)? {
            guard let serverFreshness else { return nil }
            let cursors = cursors
            return {
                await HealthSampleReplayFloor.resolvePending(
                    typeIdentifiers: typeIdentifiers,
                    cursors: cursors,
                    lease: lease,
                    fetch: serverFreshness
                )
            }
        }

        /// Moves the history rotation to the first type the run did not reach.
        static func advanceHistoryRotation(
            _ order: [String],
            results: [AnchoredHealthSampleCollector.TypeResult],
            defaults: UserDefaults
        ) {
            let byType = Dictionary(results.map { ($0.typeIdentifier, $0.history) }, uniquingKeysWith: { first, _ in first })
            guard byType.values.contains(where: { $0 != nil }) else { return }
            let reached = order.prefix { byType[$0]??.disposition != .expired }.count
            HealthCollectionRotation.advance(
                finished: reached,
                of: order.count,
                defaults: defaults,
                key: HealthCollectionRotation.historyOffsetKey
            )
        }

        /// "Resend skipped" in Sync Diagnostics: every register row of the
        /// signed-in account, under a fresh admission. `nil` when signed out or
        /// when no re-offer is composed.
        func resendSkipped() async -> HealthKitSkippedRowReoffer.Summary? {
            guard let reoffer, let lease = try? admission() else { return nil }
            return await reoffer(lease, true)
        }

        /// Maps the lease vocabulary onto the pass vocabulary. Exhaustive, so a
        /// new refusal reason cannot fall into a generic bucket.
        private static func failureClass(for refusal: HealthSyncLeaseRefusal) -> HealthSyncFailureClass {
            switch refusal {
            case .unavailableAuthentication: .notAdmitted
            case .staleSession: .staleSession
            case .cancelled: .cancelled
            }
        }

        /// Fail-closed rollback: stop the new collectors and stop every partition
        /// of the signed-in account, without deleting a cursor, clearing a
        /// quarantine, or re-enabling anything.
        func stopFailClosed(reason: String) async {
            await collector.stopObserving()
            observing = false
            guard let lease = try? admission() else { return }
            await SpeziAnchorMigrator.failClosed(
                reason: reason,
                types: Self.collectedTypeIdentifiers,
                store: cursors,
                requiring: lease
            )
        }
    }
#endif
