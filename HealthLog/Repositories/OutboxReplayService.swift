import Foundation
import Synchronization

/// Replay-Pipeline für die Outbox. Wird vom AppContainer auf Online-Wechsel und beim
/// Auth-Bootstrap getriggert. Iteriert über alle Operations, ruft den passenden
/// Repository-Endpoint, entfernt bei Erfolg, inkrementiert Versuche bei retriable
/// Fehlern, gibt nach `maxAttempts` auf und sweep't überzählige Rows aus dem
/// On-Disk-Store (sonst würden sie nach A5 unbegrenzt wachsen).
public actor OutboxReplayService {
    let outbox: OutboxQueue
    /// `internal` (not `private`) so the `+HealthKit.swift` dispatch extension
    /// can drain `.syncHealthKitSample` through the same repository the online
    /// batch path uses (mirrors the `therapyLogRepo` / `workoutsRepo` seams).
    let measurementsRepo: MeasurementsRepository
    private let moodRepo: MoodRepository
    let medicationsRepo: MedicationsRepository
    /// Optional so existing call sites (and the
    /// outbox-replay unit tests) keep compiling without wiring it. When `nil`,
    /// a `.updateThresholds` op is treated as non-retriable and dropped (same
    /// behaviour as an unknown kind) so it can never block the queue.
    private let userThresholdsRepo: UserThresholdsRepository?
    /// Optional so existing call sites + replay tests keep
    /// compiling. When `nil`, an `.updateInsightsLayout` op is treated as
    /// non-retriable and dropped (same as an unknown kind) so it can never
    /// block the queue.
    private let insightsLayoutRepo: InsightsLayoutRepository?
    /// **Bidirectional HK mood mirror on the replay path.**
    ///
    /// A successfully-replayed offline mood create/update must be mirrored into
    /// HKStateOfMind and a replayed delete must remove the mirror — closing the
    /// gap where an offline-logged mood synced to the server but never reached
    /// Apple Health. Modelled as closures rather than a direct
    /// `AnyHealthKitWriter` dependency because this file also compiles into the
    /// `HealthLogWidgets` extension target, which does not link the app-only
    /// `Stores/` layer where `AnyHealthKitWriter` lives. The app's composition
    /// root wires these to the writer (self-gated on the user's Apple-Health
    /// sync toggle — no auth → swallowed no-op); the widget + replay tests leave
    /// them `nil`.
    public typealias MoodMirror = @Sendable (MoodEntry) async -> Void
    public typealias MoodMirrorDelete = @Sendable (String) async -> Void
    private let mirrorMood: MoodMirror?
    private let mirrorMoodDelete: MoodMirrorDelete?
    /// Replay seam for the GLP-1 side-effect logbook + pen
    /// inventory CRUD. Optional so the widget extension + legacy tests that
    /// don't wire it leave it `nil`; an unwired replay of one of those kinds is
    /// dropped as non-retriable so it can't wedge the queue.
    let therapyLogRepo: MedicationTherapyLogRepository?
    /// v0.14.8 cycle marathon — drains the cycle outbox kinds. Optional so
    /// existing callers (tests) compile unchanged; the cycle arm dead-letters
    /// when unwired (matching the `.syncHealthKitSample` posture).
    let cycleRepo: CycleRepository?
    /// Drains `.uploadWorkoutBatch`. Optional so
    /// existing callers (tests, widget extension) compile unchanged; the arm
    /// dead-letters when unwired so it can never wedge the queue.
    let workoutsRepo: WorkoutsRepository?
    /// Drains the coach clarifying-question writes
    /// (adopt / dismiss). Optional so existing callers (tests, widget
    /// extension) compile unchanged; the arm dead-letters when unwired so it
    /// can never wedge the queue.
    let coachAboutMeRepo: CoachAboutMeRepository?
    /// v1.18.6 PHI — drains the labs write kinds (create/update/delete/restore
    /// lab + biomarker). Optional so the widget extension + legacy replay tests
    /// compile unchanged; the arm dead-letters when unwired so it can never wedge
    /// the queue.
    let labsRepo: LabsRepository?
    /// v1.18.6 PHI — drains the illness write kinds (create/update/delete/restore
    /// /resolve episode + day-log upsert). Optional (same posture as `labsRepo`).
    /// `internal` (not `private`) so the `+LabsIllness` dispatch extension can
    /// read it (the dispatch arms live there for `type_body_length` discipline).
    let illnessRepo: IllnessRepository?
    /// v1.25 PHI — drains the structured-records write kinds (create/update/delete
    /// allergy + family-history). Optional (same posture as `labsRepo`); the
    /// `+Records` dispatch extension reads these, so they are `internal`.
    let allergiesRepo: AllergiesRepository?
    let familyHistoryRepo: FamilyHistoryRepository?
    /// v1.25 PHI — drains the mental-health screener submit kind
    /// (`createMentalHealthAssessment`). Optional (same posture as `labsRepo`);
    /// the `+MentalHealth` dispatch extension reads it, so it is `internal`.
    let mentalHealthRepo: MentalHealthRepository?
    /// Drains the six custom-metric write kinds (definition + logged-value
    /// create/update/delete). Optional (same posture as `labsRepo`); the
    /// `+CustomMetrics` dispatch extension reads it, so it is `internal`.
    let customMetricsRepo: CustomMetricsRepository?
    /// Build 7.6 — drains the `logNutrientWater` quick-add kind.
    /// Optional (same posture as `labsRepo`); the `+Nutrients` dispatch
    /// extension reads it, so it is `internal`.
    let nutrientReadRepo: NutrientReadRepository?
    /// Drains the questions for a visit (``+VisitQuestions``). Optional, same
    /// posture as `labsRepo`.
    let visitsRepo: VisitsRepository?
    /// Whether the server lists a feature now (``isOnHoldThisPass(_:now:)``).
    let isFeatureOpen: @Sendable (ServerFeatureKey) -> Bool
    let decoder: JSONDecoder
    let maxAttempts: Int
    /// **Cross-user outbox binding.** Resolves the *currently*
    /// signed-in `KeychainKey.userID` at replay time. A row whose stamped
    /// owner differs from this value belongs to a different account (shared
    /// device, User A's queued write surviving into User B's session) and is
    /// dead-lettered instead of replayed under B's bearer token. Defaults to
    /// a live Keychain read; tests inject a deterministic provider.
    let currentUserProvider: @Sendable () -> String?

    // MARK: - audit-v0162 H1 / H-4 dependencies

    /// Minimum wall-clock age a row must reach BEFORE it is eligible to be
    /// dead-lettered (in addition to `attempts >= maxAttempts`). Default 7 days:
    /// a PHI write is only abandoned once it has been genuinely stuck for a week,
    /// never merely because a transient burst chewed through the attempt budget
    /// in minutes. Injectable so tests can drive the gate deterministically.
    let deadLetterMinAge: TimeInterval

    /// Back-off floor — an op whose `lastAttemptAt` is more recent than this is
    /// skipped this pass, so rapid replay triggers (foreground + reachability
    /// edges firing seconds apart) can't burn several attempts within minutes.
    /// `internal` for `isOnHoldThisPass` in the `+CoreDispatch` sibling.
    let attemptBackoff: TimeInterval

    /// Injectable clock (age, back-off and rate-limit hold math); tests pin it.
    let clock: @Sendable () -> Date

    /// **audit-v0162 H1 (Opt 3) — degraded-server signal.** `true` when the server
    /// answered `/api/health` but reported `degraded`. A 5xx replay failure under this
    /// condition is the server's fault, not the write's, so the attempt is NOT
    /// counted toward dead-lettering. Wired to a shared ``ServerHealthSignal`` in
    /// the composition root (init parameter, `makeOutboxReplay`);
    /// `nil` (tests / widget) reads as "not degraded".
    var serverHealthDegraded: (@Sendable () async -> Bool)?

    /// #6 — whether a pass may send at all, renewing an expired access token
    /// first (`+Session`). `nil` (tests, widget) admits every pass.
    let sessionGate: OutboxReplaySessionGate?

    /// **audit-v0162 H1 (Opt 2) — honest DLQ signal.** Invoked with the count of
    /// rows NEWLY dead-lettered in a pass so the sync footer can surface
    /// "N Einträge konnten nicht übermittelt werden" instead of a false
    /// drained-success beat. Wired to `SyncStateStore.noteDeadLettered` via
    /// ``attachDeadLetterSink(_:)`` (the store is built after this service).
    var onDeadLettered: (@Sendable (Int) async -> Void)?

    /// **Honest discard signal.** Invoked with the writes a pass
    /// stopped carrying, each named by kind + machine reason. Wired to
    /// `SyncStateStore.noteDiscarded` via ``attachDiscardSink(_:)``; `nil`
    /// (tests / widget) buffers instead of losing the event.
    var onDiscarded: (@Sendable ([OutboxDiscardNotice]) async -> Void)?

    /// Discards from a pass that ran before a sink was attached
    /// (same race, same remedy, as ``deadLetteredBeforeSink``).
    var discardedBeforeSink: [OutboxDiscardNotice] = []
    /// See ``setHealthKitDeliveryNotifier(_:)`` (`+HealthKit.swift`).
    let healthKitDeliverySlot = Mutex<HealthKitDeliveryNotifier?>(nil)
    /// See ``setAlreadyTakenNotifier(_:)`` (`+AlreadyTaken.swift`).
    let alreadyTakenSlot = Mutex<AlreadyTakenNotifier?>(nil)
    /// See ``setDosesSettledNotifier(_:)`` (`+DosesSettled.swift`).
    let dosesSettledSlot = Mutex<DosesSettledNotifier?>(nil)
    var hasSettledDoses = false
    /// See ``setDoseUnsavedNotifier(_:)`` (`+UnsavedDoses.swift`).
    var hasReopenedSpentDoses = false
    let doseUnsavedSlot = Mutex<DoseUnsavedNotifier?>(nil)

    /// **Operations the server took during THIS process' lifetime.**
    /// Belt to the persisted ``OutboxQueue/Operation/delivered`` brace: when even
    /// the delivered stamp could not be written, this still stops the drain from
    /// sending the same operation twice. `internal`, like `idRemap` above.
    var deliveredIDs: Set<UUID> = []

    /// Rows dead-lettered by a pass before a sink was attached (`+DeadLetterSink`).
    var deadLetteredBeforeSink = 0

    /// Rate-limit hold and in-pass pause budget (see `+RateLimit`).
    var rateLimit = OutboxRateLimitState()

    /// **In-pass optimistic→server id remap.** Populated when a
    /// queued `create` replays and the server assigns a real id; a dependent
    /// `update`/`delete` on the same optimistic id (same pass) is retargeted
    /// through it. Cleared at the start of every pass; cross-pass persistence is
    /// carried by the on-disk `clientEntityId` column (see `applyEntityRemap`).
    /// Written only by the pass that owns the queue.
    var idRemap: [String: String] = [:]
    /// The second row of a blood pressure that landed in this pass, by the
    /// server id of the pair. Cleared with ``idRemap``.
    var peerRemap: [String: String] = [:]

    // No shared "last created server id" any more: `dispatch(_:)`
    // returns it to the pass that sent the request (see `+Pass`).

    /// The pass guard, its watchdog state and the one-time 1.2.0
    /// update path; all explained in `+Watchdog`.
    var isRunning = false
    var runGeneration: UInt64 = 0
    var runStartedAt: Date?
    var runPhase = "idle"
    let runWatchdogTimeout: TimeInterval
    let updatePathDefaults: (@Sendable () -> UserDefaults)?
    /// Decides whether a parked batch may replay under the
    /// trigger it kept (``SyncTriggerContext/replayValue(_:)``).
    let syncTriggerGate: SyncTriggerContext

    /// How the service waits before the pass it arms for itself (`+Rerun`).
    /// `nil` (tests, widget) arms nothing: a pass then only ever starts from
    /// an outside trigger.
    let rerunSleep: (@Sendable (TimeInterval) async throws -> Void)?
    var rerun = OutboxRerunState()

    public init(
        outbox: OutboxQueue,
        measurementsRepo: MeasurementsRepository,
        moodRepo: MoodRepository,
        medicationsRepo: MedicationsRepository,
        userThresholdsRepo: UserThresholdsRepository? = nil,
        insightsLayoutRepo: InsightsLayoutRepository? = nil,
        mirrorMood: MoodMirror? = nil,
        mirrorMoodDelete: MoodMirrorDelete? = nil,
        therapyLogRepo: MedicationTherapyLogRepository? = nil,
        cycleRepo: CycleRepository? = nil,
        workoutsRepo: WorkoutsRepository? = nil,
        coachAboutMeRepo: CoachAboutMeRepository? = nil,
        labsRepo: LabsRepository? = nil,
        illnessRepo: IllnessRepository? = nil,
        allergiesRepo: AllergiesRepository? = nil,
        familyHistoryRepo: FamilyHistoryRepository? = nil,
        mentalHealthRepo: MentalHealthRepository? = nil,
        customMetricsRepo: CustomMetricsRepository? = nil,
        nutrientReadRepo: NutrientReadRepository? = nil,
        visitsRepo: VisitsRepository? = nil,
        isFeatureOpen: @escaping @Sendable (ServerFeatureKey) -> Bool = { ServerFeatureKeys.isOpen($0) },
        currentUserProvider: @escaping @Sendable () -> String? = OutboxQueue.defaultOwnerProvider,
        maxAttempts: Int = OutboxReplayService.defaultMaxAttempts,
        deadLetterMinAge: TimeInterval = 7 * 24 * 60 * 60,
        attemptBackoff: TimeInterval = 60,
        clock: @escaping @Sendable () -> Date = Date.init,
        serverHealthDegraded: (@Sendable () async -> Bool)? = nil,
        onDeadLettered: (@Sendable (Int) async -> Void)? = nil,
        onDiscarded: (@Sendable ([OutboxDiscardNotice]) async -> Void)? = nil,
        runWatchdogTimeout: TimeInterval = OutboxReplayService.defaultRunWatchdogTimeout,
        updatePathDefaults: (@Sendable () -> UserDefaults)? = nil,
        syncTriggerGate: SyncTriggerContext = .shared,
        rerunSleep: (@Sendable (TimeInterval) async throws -> Void)? = nil,
        sessionGate: OutboxReplaySessionGate? = nil
    ) {
        self.sessionGate = sessionGate
        self.outbox = outbox
        self.measurementsRepo = measurementsRepo
        self.moodRepo = moodRepo
        self.medicationsRepo = medicationsRepo
        self.userThresholdsRepo = userThresholdsRepo
        self.insightsLayoutRepo = insightsLayoutRepo
        self.mirrorMood = mirrorMood
        self.mirrorMoodDelete = mirrorMoodDelete
        self.therapyLogRepo = therapyLogRepo
        self.cycleRepo = cycleRepo
        self.workoutsRepo = workoutsRepo
        self.coachAboutMeRepo = coachAboutMeRepo
        self.labsRepo = labsRepo
        self.illnessRepo = illnessRepo
        self.allergiesRepo = allergiesRepo
        self.familyHistoryRepo = familyHistoryRepo
        self.mentalHealthRepo = mentalHealthRepo
        self.customMetricsRepo = customMetricsRepo
        self.nutrientReadRepo = nutrientReadRepo
        self.visitsRepo = visitsRepo
        self.isFeatureOpen = isFeatureOpen
        self.currentUserProvider = currentUserProvider
        self.maxAttempts = maxAttempts
        self.deadLetterMinAge = deadLetterMinAge
        self.attemptBackoff = attemptBackoff
        self.clock = clock
        self.serverHealthDegraded = serverHealthDegraded
        self.onDeadLettered = onDeadLettered
        self.onDiscarded = onDiscarded
        self.runWatchdogTimeout = runWatchdogTimeout
        self.updatePathDefaults = updatePathDefaults
        self.syncTriggerGate = syncTriggerGate
        self.rerunSleep = rerunSleep
        // Single source of truth: `JSONDecoder.hlDefault`. Vorher hatte der
        // Replay-Service eine eigene Strategie (`.iso8601` ohne fractional +
        // `.convertFromSnakeCase`) — ein latenter Footgun (Outbox-Payload wird
        // von iOS selbst encoded, also no-op heute, aber ein Encoder-Change
        // haette ein silent break verursacht). A4-Audit §6.
        decoder = .hlDefault
    }

    /// **Resolve the entity id to actually send.** Prefers an
    /// in-pass remap (the create landed earlier this same pass), then a persisted
    /// column remap (the create landed in an earlier pass and rewrote this row's
    /// `clientEntityId` to the server id), else the payload id verbatim.
    /// `internal` so the `+Records` / `+LabsIllness` dispatch arms can call it.
    ///
    /// Only a provisional id is ever replaced. `clientEntityId` names the row a
    /// write belongs to, which is not always the id asked for here: the value of
    /// a custom metric is stamped with its own id while the metric's is resolved,
    /// and a server id swapped for the stamp went to an address that does not
    /// exist.
    func resolveEntityId(_ payloadId: String, op: OutboxQueue.Operation) -> String {
        if let mapped = idRemap[payloadId] { return mapped }
        guard OutboxQueue.isProvisionalEntityID(payloadId), let landed = op.clientEntityId,
              !OutboxQueue.isProvisionalEntityID(landed) else { return payloadId }
        return landed
    }

    /// The server id a replayed `create` received (records, labs, custom
    /// metrics: the arms a dependent write can be remapped from), else `nil`.
    func dispatch(_ op: OutboxQueue.Operation) async throws -> String? {
        try await askBeforeResend(op)
        switch op.kind {
        case .createMeasurement,
             .logMood,
             .takeMedication:
            return try await dispatchCreatePath(op)
        case .updateMeasurement,
             .deleteMeasurement,
             .bulkDeleteMeasurements, .deleteHealthKitSamples,
             .updateMood,
             .deleteMood:
            try await dispatchMeasurementsAndMood(op)
        case .createMedication,
             .updateMedication,
             .deleteMedication,
             .updateIntake,
             .deleteIntake,
             .undoUnansweredIntake,
             .logMedicationIntake:
            try await dispatchMedications(op)
        case .updateThresholds, .updateInsightsLayout:
            try await dispatchUserPreferences(op)
        case .createMedicationSideEffect,
             .deleteMedicationSideEffect,
             .createMedicationInventory,
             .updateMedicationInventory,
             .deleteMedicationInventory:
            try await dispatchTherapyLog(op)
        case .logCycleDayLog,
             .updateCycleDayLog,
             .deleteCycleDayLog,
             .cyclePeriod:
            try await dispatchCycle(op)
        case .uploadWorkoutBatch:
            try await dispatchWorkoutBatch(op)
        case .coachAboutMeAdopt,
             .coachAboutMeDismissQuestion:
            try await dispatchCoachAboutMe(op)
        case .createLab,
             .updateLab,
             .deleteLab,
             .restoreLabs,
             .createBiomarker,
             .updateBiomarker,
             .deleteBiomarker:
            return try await dispatchLabs(op)
        case .createIllnessEpisode,
             .updateIllnessEpisode,
             .deleteIllnessEpisode,
             .restoreIllnessEpisode,
             .resolveIllnessEpisode,
             .upsertIllnessDayLog, .createSymptomEvent:
            return try await dispatchIllness(op)
        case .createAllergy,
             .updateAllergy,
             .deleteAllergy,
             .createFamilyHistory,
             .updateFamilyHistory,
             .deleteFamilyHistory:
            return try await dispatchRecords(op)
        case .createMentalHealthAssessment:
            try await dispatchMentalHealth(op)
        case .createCustomMetric,
             .updateCustomMetric,
             .deleteCustomMetric,
             .createCustomMetricEntry,
             .updateCustomMetricEntry,
             .deleteCustomMetricEntry:
            return try await dispatchCustomMetrics(op)
        case .logNutrientWater:
            try await dispatchNutrients(op)
        case .addVisitQuestion, .tickVisitQuestion:
            try await dispatchVisitQuestion(op)
        case .syncHealthKitSample, .uploadAppleHealthSymptoms, .deleteAppleHealthRecords:
            // Operational. Re-POSTs the persisted measurement batch
            // under the row's own owner lease and its own idempotency key; a
            // response that does not prove exact per-index acceptance stays
            // retryable. See `OutboxReplayService+HealthKit.swift`.
            try await (op.kind == .syncHealthKitSample ? dispatchHealthKitBatch(op) : dispatchAppleHealthIngest(op))
        case .unrecognized:
            // Unreachable: the quarantine gate in `runOnce` skips this row
            // before dispatch. Kept exhaustive and fail-closed so a future
            // refactor cannot route an unnameable row onto a wire path.
            throw HLError.unknown("Op-Kind \(op.kind.rawValue) is quarantined and is not replayed")
        }
        return nil
    }

    /// Pre-v0.5.x create paths (measurement / mood / take-medication).
    /// These three were the original set; their payload shapes are the
    /// domain models themselves (not wrapped `Payloads.*`).
    ///
    /// Returns the server id of a measurement or mood created offline, so a
    /// delete or edit of its `local-` row queued behind it is retargeted
    /// (`onReplaySuccess`). A row queued by an older build carries no
    /// `clientEntityId`; the in-pass remap covers its dependents by payload id.
    private func dispatchCreatePath(_ op: OutboxQueue.Operation) async throws -> String? {
        switch op.kind {
        case .createMeasurement:
            let measurement = try decoder.decode(Measurement.self, from: op.payload)
            let saved = try await measurementsRepo.replay(measurement, idempotencyKey: op.idempotencyKey)
            if let peerID = saved.bloodPressureDiastolicId, OutboxQueue.isProvisionalEntityID(measurement.id) {
                peerRemap[saved.id] = peerID
            }
            return provisionalCreateLanded(measurement.id, as: saved.id)
        case .logMood:
            let entry = try decoder.decode(MoodEntry.self, from: op.payload)
            let saved = try await moodRepo.replay(entry, idempotencyKey: op.idempotencyKey)
            // Mirror the now-synced offline mood into Apple
            // Health (server id assigned). Self-gated on the user's sync toggle
            // (no auth → swallowed no-op); anti-duped via externalUUID = server
            // id, matching the online `MoodStore.log` write path.
            await mirrorMood?(saved)
            return provisionalCreateLanded(entry.id, as: saved.id)
        case .takeMedication:
            // The kind covers two distinct payload shapes:
            //   - Legacy `IntakeUpdate` (per-intake POST via /api/medications/intake)
            //   - v0.5.3 F-4 `ReminderIntake` (bulk POST via
            //     /api/medications/intake/bulk, used by the notification
            //     action handler when no intakeId is known)
            // Try the legacy shape first to preserve replay behaviour for
            // operations already on the outbox; on failure fall back to
            // the reminder-driven shape. Both shapes are flat JSON, so a
            // mis-decode raises a `keyNotFound` (intakeId vs entry) that
            // discriminates cleanly.
            if let body = try? decoder.decode(MedicationsRepository.IntakeUpdate.self, from: op.payload) {
                _ = try await medicationsRepo.replay(body, idempotencyKey: op.idempotencyKey, queuedAt: op.createdAt)
            } else {
                let envelope = try decoder.decode(OutboxQueue.Payloads.ReminderIntake.self, from: op.payload)
                try await medicationsRepo.replayReminderIntake(
                    entry: envelope.entry,
                    idempotencyKey: op.idempotencyKey,
                    headerKey: envelope.headerKey,
                    operationID: op.id
                )
            }
        default:
            // Compiler-exhaustive switch elsewhere already filters; the assert
            // catches a future Kind being routed here by mistake.
            throw HLError.unknown("dispatchCreatePath received unexpected kind \(op.kind.rawValue)")
        }
        return nil
    }

    /// Remembers for this pass that a `local-` row landed as `serverID`.
    private func provisionalCreateLanded(_ localID: String, as serverID: String) -> String? {
        guard OutboxQueue.isProvisionalEntityID(localID), localID != serverID else { return nil }
        idRemap[localID] = serverID
        return serverID
    }

    /// v0.5.x edit/delete paths for measurement + mood.
    private func dispatchMeasurementsAndMood(_ op: OutboxQueue.Operation) async throws {
        switch op.kind {
        case .updateMeasurement:
            let p = try decoder.decode(OutboxQueue.Payloads.UpdateMeasurement.self, from: op.payload)
            let id = resolveEntityId(p.id, op: op)
            var diastolicId = p.diastolicId ?? peerRemap[id]
            // An edit of 1.7.3 never learned the second row, so the server is
            // asked. Without one the lower value would be left out without a
            // word: the edit is kept and reported instead.
            if p.kind == .bloodPressure, p.diastolicValue != nil, diastolicId == nil {
                diastolicId = try await measurementsRepo.diastolicRowID(ofPair: id)
                guard diastolicId != nil else {
                    throw HLError.server(status: 409, code: "measurement.pairUnknown", message: "Diastolic row unknown")
                }
            }
            _ = try await measurementsRepo.replayUpdate(
                id: id,
                patch: p.patch,
                kind: p.kind,
                idempotencyKey: op.idempotencyKey,
                diastolicId: diastolicId,
                diastolicValue: p.diastolicValue,
                glucoseContext: p.glucoseContext
            )
        case .deleteMeasurement:
            let p = try decoder.decode(OutboxQueue.Payloads.DeleteMeasurement.self, from: op.payload)
            try await measurementsRepo.replayDelete(id: resolveEntityId(p.id, op: op), idempotencyKey: op.idempotencyKey)
        case .bulkDeleteMeasurements:
            // Re-POSTs one ≤200-id chunk under the persisted key.
            // Tombstone-idempotent server-side, so a replay after the original
            // actually landed is a silent no-op.
            let p = try decoder.decode(OutboxQueue.Payloads.BulkDeleteMeasurements.self, from: op.payload)
            _ = try await measurementsRepo.replayBulkDelete(ids: p.ids, idempotencyKey: op.idempotencyKey)
        case .deleteHealthKitSamples:
            // Apple Health deletions kept while the server was
            // out of reach. The route takes no idempotency key (a DELETE carries
            // none) and needs none: it touches a row once, so a replay after the
            // original landed is a no-op.
            let p = try decoder.decode(OutboxQueue.Payloads.DeleteHealthKitSamples.self, from: op.payload)
            try await measurementsRepo.deleteByExternalIDs(p.externalIds)
        case .updateMood:
            let p = try decoder.decode(OutboxQueue.Payloads.UpdateMood.self, from: op.payload)
            let saved = try await moodRepo.replayUpdate(
                id: resolveEntityId(p.id, op: op),
                patch: p.patch,
                idempotencyKey: op.idempotencyKey
            )
            // Mirror the edit into Apple Health too (re-save of
            // the same externalUUID = update). Self-gated on the sync toggle.
            await mirrorMood?(saved)
        case .deleteMood:
            let p = try decoder.decode(OutboxQueue.Payloads.DeleteMood.self, from: op.payload)
            let id = resolveEntityId(p.id, op: op)
            try await moodRepo.replayDelete(id: id, idempotencyKey: op.idempotencyKey)
            // Delete the mirrored HK sample so a mood deleted
            // offline doesn't linger in Apple Health once the delete syncs.
            await mirrorMoodDelete?(id)
        default:
            throw HLError.unknown("dispatchMeasurementsAndMood received unexpected kind \(op.kind.rawValue)")
        }
    }

    /// v0.5.x CRUD paths for medications + intakes.
    private func dispatchMedications(_ op: OutboxQueue.Operation) async throws {
        switch op.kind {
        case .createMedication:
            let p = try decoder.decode(OutboxQueue.Payloads.CreateMedication.self, from: op.payload)
            _ = try await medicationsRepo.replayCreate(p.body, idempotencyKey: op.idempotencyKey)
        case .updateMedication:
            let p = try decoder.decode(OutboxQueue.Payloads.UpdateMedication.self, from: op.payload)
            _ = try await medicationsRepo.replayUpdate(id: p.id, patch: p.patch, idempotencyKey: op.idempotencyKey)
        case .deleteMedication:
            let p = try decoder.decode(OutboxQueue.Payloads.DeleteMedication.self, from: op.payload)
            try await medicationsRepo.replayArchive(id: p.id, idempotencyKey: op.idempotencyKey)
        case .updateIntake:
            let p = try decoder.decode(OutboxQueue.Payloads.UpdateIntake.self, from: op.payload)
            _ = try await medicationsRepo.replayUpdateIntake(
                medicationId: p.medicationId,
                eventId: p.eventId,
                patch: p.patch,
                replacesTake: p.replacesTake == true,
                slotAt: p.slotAt,
                seen: p.seen,
                queuedAt: op.createdAt,
                idempotencyKey: op.idempotencyKey
            )
        case .deleteIntake:
            let p = try decoder.decode(OutboxQueue.Payloads.DeleteIntake.self, from: op.payload)
            try await medicationsRepo.replayDeleteIntake(p, queuedAt: op.createdAt, idempotencyKey: op.idempotencyKey)
        case .undoUnansweredIntake:
            let mark = try decoder.decode(UnansweredIntake.self, from: op.payload)
            try await medicationsRepo.replayTakeBack(mark, queuedAt: op.createdAt, idempotencyKey: op.idempotencyKey, now: clock())
        case .logMedicationIntake:
            // Build 6.1 — re-POST the free/back-dated intake body under the
            // persisted idempotency key; server dedup folds a replay that
            // already landed.
            let p = try decoder.decode(OutboxQueue.Payloads.LogMedicationIntake.self, from: op.payload)
            _ = try await medicationsRepo.replayLogIntake(
                medicationId: p.medicationId,
                body: p.body,
                idempotencyKey: op.idempotencyKey
            )
        default:
            throw HLError.unknown("dispatchMedications received unexpected kind \(op.kind.rawValue)")
        }
    }
}

private extension OutboxReplayService {
    /// The two server-first user-preference writes share one dispatch arm so the
    /// top-level `dispatch` switch stays inside its complexity budget after
    /// Phase 07 added the fail-closed `.unrecognized` arm. Behaviour-identical:
    /// each kind still reaches exactly the handler it always did.
    func dispatchUserPreferences(_ op: OutboxQueue.Operation) async throws {
        switch op.kind {
        case .updateThresholds:
            try await dispatchThresholds(op)
        case .updateInsightsLayout:
            try await dispatchInsightsLayout(op)
        default:
            throw HLError.unknown("dispatchUserPreferences received unexpected kind \(op.kind.rawValue)")
        }
    }

    /// Replay path for `updateThresholds`. Re-issues
    /// `PUT /api/user/thresholds` with the persisted idempotency key so the
    /// server dedupes a write that may already have landed before app-kill.
    /// When the repo is unwired (tests / legacy call sites) the op is dropped
    /// as non-retriable so it can't wedge the queue.
    func dispatchThresholds(_ op: OutboxQueue.Operation) async throws {
        guard let userThresholdsRepo else {
            throw HLError.unknown("updateThresholds replay skipped: repo not wired")
        }
        let p = try decoder.decode(OutboxQueue.Payloads.UpdateThresholds.self, from: op.payload)
        _ = try await userThresholdsRepo.replayUpdate(p.patch, idempotencyKey: op.idempotencyKey)
    }

    /// Replay path for `updateInsightsLayout`. Re-issues
    /// `PUT /api/insights/layout` with the persisted idempotency key so the
    /// server dedupes a write that may already have landed before app-kill.
    /// When the repo is unwired (tests / legacy call sites) the op is dropped
    /// as non-retriable so it can't wedge the queue.
    func dispatchInsightsLayout(_ op: OutboxQueue.Operation) async throws {
        guard let insightsLayoutRepo else {
            throw HLError.unknown("updateInsightsLayout replay skipped: repo not wired")
        }
        let p = try decoder.decode(OutboxQueue.Payloads.UpdateInsightsLayout.self, from: op.payload)
        _ = try await insightsLayoutRepo.replayUpdate(p.layout, idempotencyKey: op.idempotencyKey)
    }
}
