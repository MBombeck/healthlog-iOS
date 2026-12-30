// swiftformat:disable opaqueGenericParameters
// The `Sample` generic on `handleNewSamples` / `handleDeletedObjects` must
// stay named (not `some`) because `SampleType<Sample>` references it in the
// second parameter — SwiftFormat's `opaqueGenericParameters` rule is disabled
// for the whole file to keep the protocol witness shape intact.

#if canImport(SpeziHealthKit)
    import HealthKit
    import Spezi
    import SpeziHealthKit

    #if canImport(UIKit)
        import UIKit // Observer-wake background/foreground gate
    #endif
    #if canImport(SpeziScheduler) && canImport(UserNotifications)
        // Module-qualified import — the `Task` symbol on the SpeziScheduler
        // module collides with Swift's `_Concurrency.Task`; qualifying here
        // keeps the rest of this file's `Task { … }` closures (none today,
        // but defensive against future additions) unambiguous.
        import SpeziScheduler
        import UserNotifications
    #endif

    /// Spezi `Standard` actor for HealthLog.
    ///
    /// SpeziHealthKit 1.4.x delivers sample changes through the collection-
    /// based `HealthKitConstraint` requirements (`handleNewSamples` /
    /// `handleDeletedObjects`). v0.5.5 wires the Standard up for the
    /// first cluster — Steps + ActiveEnergy — by routing observed samples
    /// through the same `MeasurementBatchUploader` + `uploadAndDecide`
    /// surface the legacy `HealthKitService` uses, so the upload behaviour,
    /// idempotency-key handling, anchor-after-200 policy, and BF-5
    /// diagnostics all stay bit-for-bit identical to the legacy per-sample
    /// path.
    ///
    /// **Coexist mode (v0.5.5 - v0.5.7):** the legacy `HealthKitService`
    /// stays authoritative for every other read type. A `useSpezi` feature
    /// flag on the legacy service filters Steps + ActiveEnergy out of its
    /// `defaultBackgroundDeliveryTypes` so we don't double-process the
    /// same samples. Until `attachUploader` is called by
    /// the composition root, observations land in the log + diagnostics
    /// counter only — anchors are advanced (`.consumed` semantics).
    ///
    /// **Why the standard owns the uploader instead of pulling it from
    /// the Spezi module graph?** `MeasurementBatchUploader` is not a Spezi
    /// `Module` — it's a plain actor that pre-dates Spezi adoption and
    /// stays the integration seam for the entire HealthKit write path
    /// (BF-5 + the legacy observer pipeline + Spezi). Modeling it as a
    /// Spezi Module would require a server-side composition root rebuild;
    /// the simpler setter-injection mirrors the existing
    /// `HealthKitService.attachUploader` shape.
    actor HealthLogStandard: Standard, HealthKitConstraint {
        /// Composition-root-injected batch uploader. nil until
        /// ``attachUploader`` runs (`AppContainer.init`
        /// in the production path).
        private var uploader: MeasurementBatchUploader?
        private var uploaderWaiters: [CheckedContinuation<MeasurementBatchUploader, Never>] = []

        /// Per-sample HR-bucket gate.
        /// Maps a sample's date → "does this date upload as 10-minute buckets"
        /// — when `true` the heartRate sample is
        /// dropped from the per-sample batch (the bucket sweep owns it). nil
        /// until ``attachUploader`` runs; when nil the gate is a no-op (no HR
        /// drop), so a pre-composition observation never loses data.
        ///
        /// Injected as a closure rather than a userID provider so the gate is
        /// hermetically testable: the production default reads
        /// ``HRUploadModeSchedule`` (the armed ``HRBucketCutoverStore`` boundary
        /// plus every operator raw/bucket switch on top of it, all stepping on
        /// UTC midnights so the answer is constant across a day) against the
        /// live user-id; tests pass a fixed predicate without touching
        /// `UserDefaults.standard`.
        private var hrCutoverGate: (@Sendable (Date) -> Bool)?

        /// Asks the HR-bucket coordinator for a sweep. Called after every
        /// page that handed heart rate to the bucket path, so dropping a raw
        /// sample and scheduling the sweep that replaces it are one step. Until
        /// 1.1.0 (289) the sweep ran only inside orchestrated passes, and the
        /// foreground pass is cancelled at its 250 ms deadline before it gets
        /// there. nil until ``attachUploader`` runs (and in tests that do not
        /// exercise the hand-off).
        /// `internal` so the `+Deletions` file can kick it too (bughunt #5).
        var hrBucketKick: (@Sendable () -> Void)?

        /// V1 (1.2, #66 / HealthLog#1173) — asks the daily-statistics
        /// coordinator for a sweep of today and yesterday, labelled with the
        /// page's trigger. Called after every page that handed cumulative rows
        /// to the statistics path: a step delivery used to be dropped here and
        /// replaced by nothing until the next full pass.
        /// `internal` so the `+Deletions` file can kick it too (bughunt #5).
        var dailyStatsKick: (@Sendable (SyncTrigger) async -> Void)?

        /// Composition-root-injected durable-retry queue. nil
        /// until ``attachUploader`` runs and in unit tests that do not exercise
        /// the retry path.
        ///
        /// **What replaced the held floor.** Until Phase 07 this slot held a
        /// handle on SpeziHealthKit's per-type `queryAnchors` LocalStorage, and a
        /// held upload recorded a "resume floor" that the next wake wrote back.
        /// That mechanism could not work: the collector persists the query anchor
        /// unconditionally after this handler returns, and the page it produced
        /// was already consumed by the query that ran *before* the handler — a
        /// rewind cannot recover it (`HealthKitDurableCursorTests`
        /// `/callbackRewindIsOverwritten` models the exact upstream order). The
        /// durable form of "this page was not accepted" is an owner-bound outbox
        /// row, which survives a restart and carries its own derived idempotency
        /// key, so that is what this slot now holds.
        var retryQueue: (any HealthSyncBatchRetryEnqueuing)?

        /// Where a row the server refused (`value_out_of_range`, …) is
        /// remembered before the cursor passes it. nil until ``attachUploader``
        /// runs; a refused row with nowhere to go holds the page.
        private var skipRegister: HealthKitSkippedRowRegister?

        /// Composition-root-injected server-deletion reconciler.
        /// nil until ``attachDeletionReconciler(_:)`` runs (and in unit tests
        /// that don't exercise the delete path). When wired, a HealthKit
        /// deletion the user makes in Apple Health is mirrored to a server
        /// delete-by-external-id so the HK→server triangle is closed for
        /// deletes too (it was previously one-way → orphaned server rows).
        /// `internal` (not `private`) so the `+Deletions` extension file owns
        /// the deletion seam + setter (file_length split).
        var deletionReconciler: (any MeasurementDeletionReconciler)?

        /// Setter-injection from the composition root. Idempotent — re-
        /// calling with the same uploader is safe; the standard simply
        /// keeps the latest reference. Tests can detach by passing nil.
        ///
        /// `userIDProvider` defaults to nil so existing test call-sites compile
        /// unchanged; the HR-bucket gate then partitions on `_anonymous`.
        /// `hrCutoverGate` defaults to nil so the production call-site can pass
        /// just a `userIDProvider` and let the standard build the real gate;
        /// tests pass an explicit gate to pin a deterministic boundary.
        /// `retryQueue` defaults to nil so existing call-sites compile
        /// unchanged; production passes the live outbox so a page the server did
        /// not terminally accept becomes a durable row instead of a stalled
        /// anchor.
        func attachUploader(
            _ uploader: MeasurementBatchUploader?,
            userIDProvider: (@Sendable () -> String?)? = nil,
            hrCutoverGate: (@Sendable (Date) -> Bool)? = nil,
            retryQueue: (any HealthSyncBatchRetryEnqueuing)? = nil,
            skipRegister: HealthKitSkippedRowRegister? = nil,
            hrBucketKick: (@Sendable () -> Void)? = nil,
            dailyStatsKick: (@Sendable (SyncTrigger) async -> Void)? = nil
        ) {
            self.uploader = uploader
            self.retryQueue = retryQueue
            self.skipRegister = skipRegister
            self.hrBucketKick = hrBucketKick
            self.dailyStatsKick = dailyStatsKick
            if let uploader {
                let waiters = uploaderWaiters
                uploaderWaiters.removeAll()
                waiters.forEach { $0.resume(returning: uploader) }
            }
            if let hrCutoverGate {
                self.hrCutoverGate = hrCutoverGate
            } else if let userIDProvider {
                // Production default — the live per-User upload-mode schedule,
                // and since #12 the bucket path's own record: a bucket-regime
                // sample is dropped only while the bucket path is healthy or
                // its day already carries accepted buckets; otherwise it stays
                // on the per-sample path (``HRBucketRawGate``).
                self.hrCutoverGate = { date in
                    HRBucketRawGate.shouldDrop(sampleDate: date, userId: userIDProvider())
                }
            } else {
                self.hrCutoverGate = nil
            }
        }

        /// Notifies the standard about a batch of newly observed HealthKit
        /// samples for `sampleType`.
        ///
        /// The mapping half is unchanged and now lives in one place
        /// (``HealthSampleWireGate``) so the app-owned collector and this Spezi
        /// witness cannot drift:
        ///
        /// 1. Anti-echo filter (samples this app wrote, carrying our external
        ///    UUID *and* authored by our own HK source).
        /// 2. Wire conversion to `HealthKitBatchEntryDTO`.
        /// 3. The HK-STATS and HR-bucket gates.
        ///
        /// What changed in Phase 07 is the fourth step. The handler no longer
        /// tries to move a cursor: SpeziHealthKit persists the query anchor
        /// unconditionally once this method returns, so nothing written here can
        /// hold it. Instead the page is classified into a
        /// ``HealthSyncPageOutcome`` and handed to the installed commit rule
        /// (``HealthSyncCursorPolicy``), which is the same rule the app-owned
        /// collector commits under. The verdict drives the honest
        /// `anchorAdvanced` diagnostic; the durable recovery for a page the
        /// server did not accept is the owner-bound outbox row the shared
        /// consumption operation writes.
        ///
        /// The `Sample` generic is bound by `SampleType<Sample>`'s own
        /// requirement (`_HKSampleWithSampleType`); every concrete
        /// resolution is therefore an `HKSample` subclass, which makes the
        /// `as HKSample` upcast sound rather than force-cast territory.
        func handleNewSamples<Sample>(
            _ addedSamples: some Collection<Sample> & Sendable,
            ofType sampleType: SampleType<Sample>
        ) async {
            guard !addedSamples.isEmpty else { return }
            // The Spezi witness owns no cursor partition, so it makes no
            // admission: there is no owner it could attribute a durable retry to.
            _ = await consumePage(
                addedSamples.map { $0 as HKSample },
                ofType: sampleType.hkSampleType.identifier,
                admitted: nil
            )
        }

        /// Maps, transmits, classifies, and reports one page.
        ///
        /// Shared by the Spezi witness above and — through
        /// ``HealthSamplePageConsuming`` — by ``AnchoredHealthSampleCollector``,
        /// which supplies the admission and then decides the cursor itself.
        ///
        /// `backfill` marks a page of the history walk.
        func consumePage(
            _ samples: [HKSample],
            ofType typeID: String,
            admitted lease: HealthSyncAuthenticatedLease?,
            backfill: Bool = false
        ) async -> HealthSyncPageOutcome {
            let gate = wireGate
            let mapping = gate.map(samples)
            if let lease { HealthKitSourceLogStore.note(samples, ownerID: lease.ownerID) }
            // CU-21 (1) — a delivery that arrives WHILE the app is backgrounded
            // IS a background sweep: iOS woke the process for it. Read once,
            // before anything posts or is kicked, so both carry it.
            let backgrounded = await Self.isApplicationBackgrounded()
            let trigger: SyncTrigger = backgrounded ? .background : SyncTriggerContext.shared.current
            // #8 — a late summed sample marks its day for the next sweep,
            // which otherwise reads only its window.
            if let earliest = mapping.cumulativeHandedOffEarliest, let lease {
                HealthKitStatsDirtyDays.mark(earliest, ownerID: lease.ownerID, defaults: .standard)
            }
            if mapping.heartRateHandedOff > 0 || mapping.cumulativeHandedOff > 0 {
                // The kicked sweeps run in their own tasks; the binding travels
                // into them, so they post under this page's trigger.
                await SyncTriggerContext.shared.bind(trigger) {
                    if mapping.heartRateHandedOff > 0 { hrBucketKick?() }
                    if mapping.cumulativeHandedOff > 0 { await dailyStatsKick?(trigger) }
                }
            }

            guard !mapping.entries.isEmpty else {
                // Distinguish "dropped SOLELY by a gate" from "genuinely nothing
                // to upload". When rows existed before the gates and none
                // survived, the real upload happens authoritatively over the
                // daily-statistics or HR-bucket path; recording zero uploaded
                // here would make every cumulative kind look permanently stuck in
                // the diagnostics surface. Nothing is posted, so no uploader is
                // resolved and an early observation is not made to wait for one.
                HLLog.healthKit
                    .info(
                        "Spezi HK \(typeID, privacy: .public) — \(mapping.readCount, privacy: .public) foreign samples, 0 entries after gate"
                    )
                // Rows handed to the daily-statistics or HR-bucket path are
                // not "uploaded" by this path; the server has not answered for
                // them here. They are counted as handed off, and that path
                // records its own server actions.
                await recordObservation(
                    identifier: typeID,
                    samplesRead: mapping.readCount,
                    tally: HealthSampleServerTally(),
                    handedOff: mapping.handedToAggregatePath ? mapping.readCount : 0,
                    anchorAdvanced: true
                )
                return HealthSyncPageOutcome(
                    postedCount: 0,
                    entries: [],
                    transportThrew: false,
                    durableRetryPersisted: false,
                    durableRetryFailed: false,
                    leaseIsCurrent: true,
                    wasCancelled: false
                )
            }

            let consumption = await HealthSampleConsumption(
                uploader: resolvedUploader(logging: typeID),
                gate: gate,
                retry: retryQueue,
                skipRegister: skipRegister
            )

            // CU-21 (1) — in the background the page posts under `.background`.
            // In the foreground no window is opened, so an enclosing BGTask
            // window or a pass binding is not overwritten.
            let (outcome, tally) = if backgrounded {
                await SyncTriggerContext.shared.withTrigger(.background) {
                    await consumption.transmitReporting(mapping, admitted: lease, asBackfill: backfill)
                }
            } else {
                await consumption.transmitReporting(mapping, admitted: lease, asBackfill: backfill)
            }

            // The single decision point. `installed` is the rule production runs;
            // it is compared against `required` by the Wave-0 matrix.
            let advanced = HealthSyncCursorPolicy.installed.decide(outcome) == .commit
            // The honest counts: only rows the server stored are
            // uploaded, and a held page claims nothing (it is read again).
            await recordObservation(
                identifier: typeID,
                samplesRead: mapping.readCount,
                tally: advanced ? tally : HealthSampleServerTally(),
                handedOff: 0,
                anchorAdvanced: advanced
            )
            return outcome
        }

        /// The mapping/gate configuration this standard currently runs.
        ///
        /// The five cumulative HK identifiers (Steps + ActiveEnergy included)
        /// flow through `HealthKitStatisticsSyncCoordinator` with
        /// `externalId="stats:<id>:<YYYY-MM-DD>"`, so the per-sample batch path
        /// never uploads them: a raw row and a `stats:` row carry different
        /// external ids the server cannot collapse, so a day that got both would
        /// double-count in the nightly rollup. Anchors still advance. Heart rate
        /// goes through the bucket gate once ``attachUploader`` installed it.
        private var wireGate: HealthSampleWireGate {
            HealthSampleWireGate(
                dailyStatsEnabled: true,
                hrBucketGate: hrCutoverGate
            )
        }

        /// The attached uploader, waiting for composition when an observation
        /// arrives before `attachUploader` has run. Unchanged from the
        /// pre-Phase-07 path: an early observation is retained, never dropped.
        private func resolvedUploader(logging typeID: String) async -> MeasurementBatchUploader {
            if let uploader { return uploader }
            HLLog.healthKit
                .debug(
                    "Spezi HK \(typeID, privacy: .public) observed before uploader attached — page retained"
                )
            return await withCheckedContinuation { continuation in
                uploaderWaiters.append(continuation)
            }
        }

        /// **CU-21 (1)** — is the app currently backgrounded? `UIApplication` is
        /// `@MainActor`-isolated, so the actor-isolated `handleNewSamples` has
        /// to hop for the read. Non-UIKit builds answer `false` (no background
        /// runtime to speak of).
        private static func isApplicationBackgrounded() async -> Bool {
            #if canImport(UIKit)
                await MainActor.run { UIApplication.shared.applicationState == .background }
            #else
                false
            #endif
        }

        /// Hop to MainActor to bump the BF-5 diagnostics counter.
        /// `HKSyncDiagnostics.shared.recordObservation` is `@MainActor`
        /// because it backs a SwiftUI surface; the actor-isolated
        /// `handleNewSamples` cannot reach it directly.
        private func recordObservation(
            identifier: String,
            samplesRead: Int,
            tally: HealthSampleServerTally,
            handedOff: Int,
            anchorAdvanced: Bool
        ) async {
            await MainActor.run {
                HKSyncDiagnostics.shared.recordObservation(
                    identifier: identifier,
                    samplesRead: samplesRead,
                    samplesUploaded: tally.accepted,
                    samplesSkipped: tally.skipped,
                    samplesParked: tally.parked,
                    samplesHandedOff: handedOff,
                    anchorAdvanced: anchorAdvanced
                )
                // #66 P0.1 (Baustein 4) — a delivery while backgrounded is the
                // vital-sign background path; record it as honest evidence.
                #if canImport(UIKit)
                    if UIApplication.shared.applicationState == .background {
                        HKSyncDiagnostics.shared.recordWake(.observer)
                    }
                #endif
            }
        }
    }

    // MARK: - App-owned collection

    /// The mapping/transmission seam ``AnchoredHealthSampleCollector`` calls.
    ///
    /// The collector owns *when* a page is read and whether its cursor moves; the
    /// standard owns the anti-echo filter, the wire conversion, and the two upload
    /// gates. Sharing this one implementation is what keeps the app-owned path and
    /// the Spezi witness from drifting into two different definitions of "what we
    /// send".
    extension HealthLogStandard: HealthSamplePageConsuming {
        func consume(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncPageOutcome {
            await consumePage(samples, ofType: typeIdentifier, admitted: lease)
        }

        func consumeHistory(
            _ samples: [HKSample],
            ofType typeIdentifier: String,
            requiring lease: HealthSyncAuthenticatedLease
        ) async -> HealthSyncPageOutcome {
            await consumePage(samples, ofType: typeIdentifier, admitted: lease, backfill: true)
        }
    }

    // MARK: - SpeziScheduler integration (Phase E)

    #if canImport(SpeziScheduler) && canImport(UserNotifications)
        /// `SchedulerNotificationsConstraint` lets the app's `Standard`
        /// intercept + rewrite the `UNMutableNotificationContent` Spezi-
        /// Scheduler builds before it lands on the user-notification
        /// center. We use it as the single seam that preserves the
        /// existing 3-action medication category contract:
        ///
        /// 1. `categoryIdentifier` is rewritten from Spezi's derived
        ///    `edu.stanford.spezi.scheduler.notification.category.<raw>`
        ///    back to our `MEDICATION_REMINDER` — that's the id the
        ///    existing `UNNotificationCategory` registers its 3 actions
        ///    (Genommen / Snooze 15 Min / Übersprungen) under, so the
        ///    banner renders the chrome the operator validated on
        ///    TestFlight.
        /// 2. `userInfo` is shaped to match `NotificationService.medication-
        ///    UserInfo(...)` — `medicationId` + `scheduleId` + `scheduled-
        ///    For` + `eventType`. That is exactly what `dispatchAction`
        ///    parses via `APNsPayload.parse(userInfo:)` to drive the
        ///    server `recordFromReminder(...)` round-trip on "Genommen"
        ///    or "Übersprungen". Without this rewrite the action handler
        ///    would fall through to the deep-link path and the server
        ///    mark-intake would never fire.
        ///
        /// The `borrowing` parameters compile-check cleanly here because
        /// `UNMutableNotificationContent` is a `class` — its mutators
        /// don't require `inout`, and `borrowing` only forbids re-binding
        /// the parameter, not calling reference-type setters on it.
        extension HealthLogStandard: SchedulerNotificationsConstraint {
            // Witness for `SchedulerNotificationsConstraint.notification-
            // Content(for:content:)`. The protocol declares the method
            // `@MainActor`; we honour that here without an explicit
            // `nonisolated` because `HealthLogStandard` itself is an
            // `actor` and the constraint hook needs to hop to the main
            // actor anyway (`UNMutableNotificationContent.userInfo` is
            // not marked Sendable and Spezi expects to read the rewrite
            // before the request lands on `UNUserNotificationCenter`).
            @MainActor
            func notificationContent(
                for task: borrowing SpeziScheduler.Task,
                content: borrowing UNMutableNotificationContent
            ) {
                // Only medication tasks get the rewrite — leave any
                // future Spezi-scheduled categories (questionnaires,
                // measurements) on the upstream defaults.
                guard task.category == .medication else { return }

                // The actual rewrite lives in the pure static helper so
                // tests can exercise it without booting a real
                // `SpeziScheduler.Task` (which would require a full Spezi
                // module graph). Only the inputs the helper needs —
                // the Spezi-derived task id and the mutable content —
                // cross the boundary here.
                Self.rewriteMedicationNotificationContent(
                    taskID: task.id,
                    content: content,
                    isRunwayTail: task.tags.contains(MedicationsSchedulerModule.runwayTailTag),
                    plannedSlot: MedicationsSchedulerModule.accountSlot(fromTags: task.tags)
                )
            }

            /// Pure rewrite applied to a Spezi-derived medication banner.
            ///
            /// Splitting this out of the protocol witness above gives us
            /// a hermetically testable surface that pins the four
            /// invariants the operator-validated TestFlight banner
            /// relies on:
            ///
            /// 1. `interruptionLevel == .timeSensitive` so the banner
            ///    breaks through Focus / Do Not Disturb. Pairs with the
            ///    `com.apple.developer.usernotifications.time-sensitive`
            ///    entitlement (set in `HealthLog.entitlements`); without
            ///    both the system silently demotes back to `.active`.
            ///    Medication adherence is the canonical Apple use-case
            ///    for time-sensitive — questionnaires + achievement
            ///    banners intentionally stay on `.active` by virtue of
            ///    the `task.category == .medication` guard in the
            ///    witness above.
            /// 2. `badge` nil-ed out so the centrally-driven
            ///    `MedicationsStore.dueOrMissedCount` stays the single
            ///    source of truth.
            /// 3. `categoryIdentifier == "MEDICATION_REMINDER"` so iOS
            ///    renders the 3-action chrome the operator validated.
            /// 4. `userInfo` shaped to
            ///    `NotificationService.medicationUserInfo(...)` so the
            ///    action handler can POST the server mark-intake on
            ///    "Genommen" / "Übersprungen".
            ///
            /// `@MainActor` because `UNMutableNotificationContent`'s
            /// mutators are not Sendable and Spezi expects the rewrite
            /// on the main actor (mirrors the witness contract).
            @MainActor
            static func rewriteMedicationNotificationContent(
                taskID: String,
                content: UNMutableNotificationContent,
                isRunwayTail: Bool = false,
                plannedSlot: Date? = nil
            ) {
                // W-B188 (AUDIT-SEC-b187 High) — when the user opted in to
                // "hide medication name on lock screen", redact the visible
                // text: the title (set by `MedicationsSchedulerModule.
                // localizedTitle` to the raw drug NAME) becomes a generic
                // localized label and the body (the DOSE) is dropped. The
                // `userInfo` rewrite below still carries `medicationId`, so
                // the 3-action chrome (Taken / Snooze / Skipped) keeps working
                // — only the human-readable PHI on the lock screen is hidden.
                // Default OFF → no behaviour change unless the user opts in.
                if LockScreenPrivacy.hideMedicationName() {
                    content.title = String(localized: "Medication reminder")
                    content.body = ""
                }

                // R5 — the last armed dose of a course that goes on. If no
                // reconcile extends the runway before it fires, this is the last
                // local reminder; say so instead of falling silent. The line names
                // no medication, so it stays under the lock-screen redaction.
                if isRunwayTail {
                    let hint = String(localized: "notif.med.runwayTail.hint")
                    content.body = content.body.isEmpty ? hint : "\(content.body)\n\(hint)"
                }

                // Promote the banner to time-sensitive so it breaks
                // through Focus / Do Not Disturb. Without this — and
                // without the matching entitlement — the system silently
                // demotes back to `.active` and the user never sees the
                // banner mid-Focus.
                content.interruptionLevel = .timeSensitive
                // Hide content in notifications: the dose reminder is stored
                // with the neutral text only.
                NotificationContentPrivacy.apply(to: content, kind: .reminder)

                // The App-Badge is driven centrally
                // from `MedicationsStore.dueOrMissedCount`. Explicitly
                // nil-out any Spezi-derived `badge` so a delivered
                // banner does not bump the badge in parallel — the next
                // `refreshBadge(from:)` call will publish the
                // authoritative number.
                content.badge = nil

                // Read the task-context user-info we wrote at
                // `createOrUpdateTask` time. The Spezi `@dynamicMember-
                // Lookup` on `Task.Context` is via the
                // `@Property(coding:)` macro; we keep the metadata in a
                // plain dictionary on the task's `userInfo` field via
                // `MedicationsSchedulerModule.taskUserInfo(...)`.
                let medicationId = MedicationsSchedulerModule
                    .medicationId(fromTaskID: taskID)
                let scheduleId = MedicationsSchedulerModule
                    .scheduleId(fromTaskID: taskID)

                // Rewrite the category id so the banner picks up the
                // existing `MEDICATION_REMINDER` action set. The
                // upstream Spezi-derived id is shadowed.
                content.categoryIdentifier = RelayCategoryIdentity.medication()

                // Shape the userInfo dict to the canonical
                // `medicationUserInfo(...)` contract. The `scheduledFor`
                // we attach here is only a placeholder: this hook runs when
                // Spezi BUILDS the request (every reconcile), sees task +
                // content but never the trigger, and the occurrence start
                // lives only in the request identifier. The action handler
                // therefore ignores this value for `speziScheduled` banners.
                // A single occurrence brings its slot along (`plannedSlot`,
                // from the task's tag); a repeating one is read from the
                // delivery date (`MedicationReminderSlot.booking`).
                let scheduledFor = Date()
                if let medicationId {
                    var userInfo = NotificationService.medicationUserInfo(
                        medicationId: medicationId,
                        scheduleId: scheduleId,
                        scheduledFor: scheduledFor
                    )
                    // Mark this banner as Spezi-driven so logs +
                    // observability can tell it apart from a server APNs
                    // push. Mirrors the `localBackup: true` marker the
                    // legacy `scheduleLocalBackups` builder used.
                    userInfo["speziScheduled"] = true
                    userInfo[ResolvedReminderPlan.accountTimeZoneKey] = ProfileTimeZoneBox.shared.current.identifier
                    if let plannedSlot {
                        userInfo[ResolvedReminderPlan.plannedSlotKey] = NotificationService.iso8601String(from: plannedSlot)
                    }
                    content.userInfo = userInfo
                }
                NotificationGrouping.apply(to: content, eventType: NotificationService.categoryMedication)
            }
        }
    #endif
#endif
