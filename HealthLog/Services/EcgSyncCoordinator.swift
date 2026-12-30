import Foundation

/// Platform-agnostic seam for the ECG upload path (GH #74, server v1.35.3), so
/// `AppContainer` can hold an `EcgSyncing?` slot and the wake paths can call
/// one method. Mirrors ``NutrientDailySyncing``.
public protocol EcgSyncing: AnyObject, Sendable {
    /// Upload every ECG recording HealthKit has not handed us yet.
    /// Fire-and-forget: the coordinator self-gates on the device-local opt-in
    /// and a present auth token, so it is safe to call unconditionally from a
    /// wake path.
    func triggerEcgSync() async
}

/// Uploads Apple-Watch ECG recordings to `POST /api/insights/ecg`
/// (GH #74, server v1.35.3).
///
/// ## What it does
///
/// One anchored pass over HealthKit's `HKElectrocardiogram` samples: read the
/// metadata of everything new, then for each recording in turn read its trace,
/// convert it to integer microvolts, POST it as a single request, and drop it.
/// One recording per request — the route takes no batch — and **one waveform in
/// memory at a time**, which is the whole reason the source seam separates
/// metadata from voltages.
///
/// ## Gates (two, both fail-closed)
///
/// 1. **Device-local opt-in.** The ECG read type is deliberately kept out of the
///    onboarding sheet; nothing runs until the user turns the switch on
///    (``EcgHealthSyncStore``). Without it we would neither hold the permission
///    nor be entitled to it.
/// 2. **Auth token.** No session, nothing to upload to.
///
/// **No module gate** (server v1.39). `POST /api/insights/ecg` carries no AI
/// gate and no module gate: a recording is device data, and the `insights`
/// module means "AI analysis" only. Build 279 gated the sweep on `insights`;
/// migration 0343 switched that module off for every "Hide Coach" account, so
/// their recordings waited behind the held anchor. With the gate gone the next
/// sweep reads from that same anchor and uploads them. Should a server still
/// answer `403`, the sweep stops and holds the anchor (see the error classes).
///
/// ## Which recordings, and how often
///
/// An `HKAnchoredObjectQuery` anchor, persisted per user in `UserDefaults`
/// (battery rationale — PROJECT_GUIDE.md), exactly like the workout and heart-event
/// importers. The anchor is **insertion-ordered**, not date-ordered: a strip
/// recorded on holiday and only synced off the watch two weeks later still
/// arrives as new, which a `recordedAt` cursor would silently skip. There is no
/// observer query and no full re-scan per wake — a full scan for a datum that
/// appears a few times a year would be pure waste; the sweep rides the wake
/// paths that already exist.
///
/// **Empty and denied reads look identical**, because HealthKit refuses to say
/// whether read permission was granted: a denied type answers exactly like an
/// empty one. Therefore an empty sweep does **not** persist its anchor — only an
/// `inserted`, `updated`, or `duplicate` result is allowed to advance it. This
/// keeps delivery fail-closed if authorization or store visibility changes.
///
/// **Restore from backup.** `UserDefaults` and HealthKit both come back, so in
/// the good case the cursor resumes where it was. If the restored anchor no
/// longer matches the restored store, HealthKit answers with everything, and
/// every recording is re-sent — where each one lands as `duplicate` (200) and
/// writes nothing, because `HKSample.uuid` survives the restore and the
/// server's second unique index on `(userId, source, recordedAt,
/// samplingFrequency)` catches even the case where it does not. The worst
/// outcome of a restore is therefore some redundant traffic, never a duplicated
/// or lost recording. That is precisely what the server built the second index
/// for.
///
/// ## Errors are four different things
///
/// - **Success** — `inserted` / `updated` / `duplicate`, all three.
/// - **Rejected/unreadable** (`4xx` that is neither gate nor rate limit; an
///   unreadable or over-long trace) — count it and carry on with the remainder,
///   but retain the shared anchor. A fixed/recovered candidate must be able to
///   retry it; only a released success consumes a recording.
/// - **Gated** (`403`) / **unauthenticated** (`401`) — stop the sweep, hold the
///   anchor, do not retry.
/// - **Wait** (`429`) — sit the named wait out inside the sweep's pause budget
///   and re-send the same recording; a longer wait stops the sweep, holds the
///   anchor, and the next wake does not knock before the named instant.
/// - **Transport** (network, offline, 5xx) — stop the sweep, hold the anchor,
///   resume on the next wake.
///
/// ## Progress survives a held anchor
///
/// Every confirmed recording is remembered per account
/// (``EcgConfirmedLedger``) and never posted again while the anchor still
/// covers it, and each fetch is sent newest first. A sweep that stops halfway
/// therefore resumes where it stopped instead of replaying the whole list into
/// the same rate limit — see `EcgSyncProgress.swift`.
///
/// **No Outbox.** The retry queue for this path is the HealthKit store itself:
/// holding the anchor makes the next wake re-read exactly the recordings that
/// did not land, and the ledger plus the recording's own identity make the
/// re-read a no-op for the ones that did. Copying a decrypted 15 000-sample waveform into
/// the Outbox's SQLite file to achieve the same thing would put health data in
/// a store that outlives the request for no gain at all.
///
/// ## Nothing about the trace is ever logged
///
/// Every log line here is a count, a status word or an error class. No sample,
/// no verdict, no timestamp of a recording.
public actor EcgSyncCoordinator {
    private let source: any EcgRecordingSource
    private let repo: EcgRepository
    private let keychain: KeychainStoring
    /// Reads the device-local opt-in on the main actor, injected as a closure so
    /// the actor stays free of a `@MainActor` store reference.
    private let isOptedIn: @Sendable () async -> Bool
    /// `UserDefaults` is not `Sendable` — injected behind a provider closure
    /// (same pattern as ``NutrientDailySyncCoordinator``).
    private let defaultsProvider: @Sendable () -> UserDefaults
    /// Test seam for a failed durable cursor write. Production uses the
    /// UserDefaults write + read-back path below.
    private let anchorPersistenceOverride: (@Sendable (Data, String) -> Bool)?
    /// The Phase-06/07 account authority, when the
    /// composition root has one to give.
    ///
    /// It never *widens* this path: the sweep's owner and bearer are still
    /// captured from the Keychain before the first suspension, exactly as Phase
    /// 06 built it. What an admission adds is a second, independent authority —
    /// the session generation — so a same-owner re-login invalidates a sweep the
    /// bearer comparison alone would have let continue, and the partition this
    /// coordinator resets is named by a ``HealthSyncOwnerLease`` rather than by
    /// whoever the Keychain happens to hold when the reset finally runs.
    private let admission: HealthSyncImporterAdmission?
    /// Wall clock for the 429 hold. Injected so a test can run a limiter on
    /// the same clock its sleeper advances.
    let clock: @Sendable () -> Date
    /// The server's last 429, shared by every sweep of this coordinator.
    var pacer = EcgRateLimitPacer()

    /// The partition the most recent admitted sweep ran under. This — not a
    /// live Keychain read — is what `resetAnchor()` clears.
    private var capturedPartition: EcgAnchorPartition?
    /// Sweeps this coordinator owns, so a teardown can cancel and drain them
    /// instead of racing them.
    private var ownedSweeps: [UUID: Task<EcgSyncSummary, Never>] = [:]

    var defaults: UserDefaults {
        defaultsProvider()
    }

    /// Per-user anchor key prefix.
    static let anchorKeyPrefix = "hl.ecg.hk.anchor."
    /// Per-user key prefix of the confirmed-recording ledger.
    static let confirmedKeyPrefix = "hl.ecg.hk.confirmed."

    /// One account's ECG cursor identity, captured before any suspension.
    ///
    /// `ownerLease` is present once the composition root binds an admission; the
    /// storage key is identical either way, because both authorities name the
    /// same signed-in user. Keeping the lease is what makes the reset target an
    /// *admitted* account rather than a remembered string.
    struct EcgAnchorPartition: Sendable {
        let ownerUserID: String
        let storageKey: String
        let ownerLease: HealthSyncOwnerLease?

        /// The ledger key of the same account, derived from the anchor key so
        /// the two can never name different partitions.
        var confirmedKey: String {
            EcgSyncCoordinator.confirmedKeyPrefix
                + storageKey.dropFirst(EcgSyncCoordinator.anchorKeyPrefix.count)
        }

        /// `true` while this partition's account is still the live one. A
        /// coordinator with no owner lease has only the sweep's own bearer
        /// check, which the caller applies separately.
        var isCurrent: Bool {
            ownerLease?.isCurrent ?? true
        }
    }

    public init(
        source: any EcgRecordingSource,
        repo: EcgRepository,
        keychain: KeychainStoring,
        isOptedIn: @escaping @Sendable () async -> Bool,
        defaultsProvider: @escaping @Sendable () -> UserDefaults = { .standard },
        anchorPersistenceOverride: (@Sendable (Data, String) -> Bool)? = nil,
        admission: HealthSyncImporterAdmission? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.source = source
        self.repo = repo
        self.keychain = keychain
        self.isOptedIn = isOptedIn
        self.defaultsProvider = defaultsProvider
        self.anchorPersistenceOverride = anchorPersistenceOverride
        self.admission = admission
        self.clock = clock
    }

    // MARK: - Sweep

    /// Runs one sweep. Returns the tally; tests assert against the counters and
    /// the captured request payloads.
    @discardableResult
    public func sync() async -> EcgSyncSummary {
        guard await isOptedIn() else {
            HLLog.healthKit.debug("ECG sync skipped — opt-in off")
            return .zero
        }
        guard let authLease = captureAuthenticationLease() else {
            HLLog.healthKit.debug("ECG sync skipped — no auth token")
            return .zero
        }
        guard authLease.isCurrent else {
            return EcgSyncSummary(stoppedBecause: .transport)
        }
        // The partition is captured here, before the first suspension, and it is
        // what a later teardown clears. An admitted owner lease, when the
        // composition root bound one, must agree with the bearer capture: two
        // authorities naming two different accounts is precisely the A→B window,
        // and the honest answer is to run nothing.
        guard let partition = capturePartition(for: authLease) else {
            return EcgSyncSummary(stoppedBecause: .unauthorized)
        }
        capturedPartition = partition
        if let reset = HealthDataResetResync.owed(by: .ecgUpload, ownerID: partition.ownerUserID, defaults: defaults) {
            defaults.removeObject(forKey: partition.storageKey)
            defaults.removeObject(forKey: partition.confirmedKey)
            reset.settle()
        }
        let storedAnchor = defaults.data(forKey: partition.storageKey)

        let fetched: EcgSourceFetchResult
        do {
            fetched = try await source.fetchRecordings(since: storedAnchor)
        } catch {
            HLLog.healthKit.error(
                "ECG metadata fetch failed: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
            )
            return EcgSyncSummary(stoppedBecause: .transport)
        }
        guard authLease.isCurrent, partition.isCurrent else {
            return EcgSyncSummary(stoppedBecause: .transport)
        }

        let (summary, retainUpload) = await uploadRecordings(
            fetched.recordings,
            requiring: authLease,
            within: partition
        )
        // Deletions in Apple Health go out before the anchor may pass them.
        var retainAnchor = retainUpload
        if !retainUpload { retainAnchor = await deliverDeletions(fetched.deletedIDs, requiring: authLease) }
        return advanceAnchorIfEarned(
            summary: summary,
            retainAnchor: retainAnchor,
            fetched: fetched,
            storedAnchor: storedAnchor,
            requiring: authLease,
            within: partition
        )
    }

    /// Sends the page's deletions and those kept while the route was closed;
    /// while it is closed they wait in their own list. `true` when the anchor
    /// must hold because a send failed.
    private func deliverDeletions(_ deletedIDs: [String], requiring authLease: EcgUploadAuthenticationLease) async -> Bool {
        let all = AppleHealthPendingDeletions.toSend(
            deletedIDs,
            .ecg,
            ownerID: authLease.ownerUserID,
            routeOpen: AppleHealthIngestCapability.isAvailable(.appleHealthDeletes, defaults: defaults),
            defaults: defaults
        )
        guard !all.isEmpty else { return false }
        do {
            for start in stride(from: 0, to: all.count, by: AppleHealthDeleteDomain.maxIDsPerRequest) {
                let end = min(start + AppleHealthDeleteDomain.maxIDsPerRequest, all.count)
                try await repo.deleteAppleHealthRecordings(Array(all[start ..< end]), requiring: authLease)
            }
            AppleHealthPendingDeletions.clear(.ecg, ownerID: authLease.ownerUserID, defaults: defaults)
            return false
        } catch where AppleHealthDeleteRefusal.isFinal(error) {
            AppleHealthPendingDeletions.clear(.ecg, ownerID: authLease.ownerUserID, defaults: defaults)
            return false
        } catch {
            return true
        }
    }

    /// The tail of a sweep: decide whether this pass earned the fetched anchor,
    /// and write it into the captured partition if it did.
    ///
    /// Split out of ``sync()`` so the cursor decision is one readable rule rather
    /// than the fifth branch of a long method. Only the three released success
    /// statuses consume the fetched anchor; every validation, waveform, auth,
    /// rate-limit, transport, cancellation or persistence failure leaves
    /// HealthKit itself as the retry queue.
    private func advanceAnchorIfEarned(
        summary: EcgSyncSummary,
        retainAnchor: Bool,
        fetched: EcgSourceFetchResult,
        storedAnchor: Data?,
        requiring authLease: EcgUploadAuthenticationLease,
        within partition: EcgAnchorPartition
    ) -> EcgSyncSummary {
        var summary = summary
        if retainAnchor || Task.isCancelled {
            if Task.isCancelled, summary.stoppedBecause == nil {
                summary.stoppedBecause = .transport
            }
            return summary
        }
        guard !Self.shouldSkipAnchorSave(
            hadPersistedAnchor: storedAnchor != nil,
            fetchedCount: fetched.recordings.count + fetched.deletedIDs.count
        ) else {
            HLLog.healthKit.debug("ECG sweep empty — anchor NOT advanced (read auth pending or no visible history)")
            return summary
        }
        guard let anchor = fetched.anchor else { return summary }
        guard authLease.isCurrent, partition.isCurrent else {
            summary.stoppedBecause = .transport
            return summary
        }
        guard persistAnchor(anchor, replacing: storedAnchor, forKey: partition.storageKey) else {
            summary.stoppedBecause = .persistence
            return summary
        }
        // The anchor now stands past every recording of this fetch; HealthKit
        // will not hand them out again, so the ledger lets go of them.
        EcgConfirmedLedger(defaults: defaults, key: partition.confirmedKey)
            .remove(fetched.recordings.map(\.id))
        return summary
    }

    /// **Do not advance the cursor on an empty sweep.** HealthKit does not reveal
    /// whether an empty result means no recordings or denied read access. More
    /// importantly, the released contract only lets `inserted`, `updated`, or
    /// `duplicate` consume the fetched anchor. Retaining an established cursor
    /// on an empty result trades a cheap repeated query for fail-closed delivery.
    /// Pure + static so the policy is testable without HealthKit.
    static func shouldSkipAnchorSave(hadPersistedAnchor _: Bool, fetchedCount: Int) -> Bool {
        fetchedCount == 0
    }

    /// Clear the per-user cursor (logout / user change / opt-out), so the next
    /// user never inherits this one's position in the ECG stream.
    ///
    /// **The owner is captured, then the work is drained,
    /// then the partition is cleared.** In that order, and the order is the fix.
    ///
    /// The shipped version chose its key from a live Keychain read at the moment
    /// the reset ran. Every caller reaches it from inside the logout cascade —
    /// which wipes the Keychain user id and dispatches the HealthKit cleanup
    /// separately — so the read could observe a half-wiped id and clear the
    /// `_anonymous` partition, stranding the account's real cursor; and if a
    /// replacement account had already signed in, it cleared *that* account's
    /// cursor instead. Both are mutations of a partition this reset never owned.
    ///
    /// Now the key comes from the partition the last admitted sweep ran under
    /// (falling back to one Keychain read taken *here*, before any suspension,
    /// when this process never swept). In-flight owned sweeps are cancelled and
    /// awaited before the removal, so nothing can re-write the key afterwards,
    /// and an A→B switch that lands during the drain cannot redirect the removal
    /// onto B — the key was decided before the drain began.
    public func resetAnchor() async {
        let key = capturedPartition?.storageKey ?? anchorKey()
        let confirmedKey = capturedPartition?.confirmedKey
            ?? Self.confirmedKeyPrefix + key.dropFirst(Self.anchorKeyPrefix.count)
        let draining = ownedSweeps
        ownedSweeps.removeAll()
        for task in draining.values {
            task.cancel()
        }
        for task in draining.values {
            _ = await task.value
        }
        defaults.removeObject(forKey: key)
        // The progress goes with the cursor: the next account (or the
        // same one after a re-enable) starts from its own, empty ledger.
        defaults.removeObject(forKey: confirmedKey)
        capturedPartition = nil
    }

    /// Names the account this sweep belongs to, before the first suspension.
    ///
    /// Returns `nil` only when an admission is bound and refuses to agree with
    /// the bearer capture — a disagreement between the two authorities is an
    /// account boundary in progress, and running under either guess is the exact
    /// harm this phase closes.
    private func capturePartition(for authLease: EcgUploadAuthenticationLease) -> EcgAnchorPartition? {
        guard let admission else {
            return EcgAnchorPartition(
                ownerUserID: authLease.ownerUserID,
                storageKey: anchorKey(for: authLease.ownerUserID),
                ownerLease: nil
            )
        }
        guard let lease = try? admission.provider(for: .ecg)() else {
            // No admitted session (the composition has not activated one yet).
            // The bearer capture still stands on its own, so the sweep proceeds
            // under it rather than silently stopping ECG delivery.
            return EcgAnchorPartition(
                ownerUserID: authLease.ownerUserID,
                storageKey: anchorKey(for: authLease.ownerUserID),
                ownerLease: nil
            )
        }
        let owner: HealthSyncOwnerLease = lease.owner
        guard owner.ownerID == authLease.ownerUserID else {
            HLLog.healthKit.error("ECG sync refused — the admitted account is not the one this sweep captured")
            return nil
        }
        return EcgAnchorPartition(
            ownerUserID: owner.ownerID,
            storageKey: anchorKey(for: owner.ownerID),
            ownerLease: owner
        )
    }

    // MARK: - One recording

    /// Internal (not `private`) so the error-classification test can assert the
    /// four classes directly, without a network round-trip per case.
    enum RecordingOutcome: Equatable {
        case accepted(EcgIngestStatus)
        case skipped(EcgSyncSkipReason)
        case halted(EcgSyncStopReason)
    }

    private func persistAnchor(_ anchor: Data, replacing previous: Data?, forKey key: String) -> Bool {
        let persisted: Bool
        if let anchorPersistenceOverride {
            persisted = anchorPersistenceOverride(anchor, key)
        } else {
            defaults.set(anchor, forKey: key)
            persisted = defaults.data(forKey: key) == anchor
        }
        guard !persisted else { return true }
        if let previous {
            defaults.set(previous, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        return false
    }

    /// Read one trace, convert it, send it, drop it.
    func upload(
        _ recording: EcgSourceRecording,
        requiring authLease: EcgUploadAuthenticationLease
    ) async -> RecordingOutcome {
        // The ceiling is checked against METADATA, so an over-long recording
        // never costs the memory of its own waveform. Skipped, never truncated.
        guard recording.sampleCount <= EcgIngestRequestDTO.maxSamples else {
            // M-7 reviewed: two sample COUNTS. Not a value, not a verdict, not a
            // timestamp — nothing that says anything about the person or the
            // recording beyond how long it is.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.info(
                "ECG recording skipped — \(recording.sampleCount, privacy: .public) samples exceeds route limit \(EcgIngestRequestDTO.maxSamples, privacy: .public)"
            )
            return .skipped(.tooManySamples)
        }

        let volts: [Double]
        do {
            volts = try await source.voltages(forRecordingID: recording.id)
        } catch {
            HLLog.healthKit.error(
                "ECG waveform read failed: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
            )
            return .skipped(.waveformUnavailable)
        }
        guard authLease.isCurrent else { return .halted(.transport) }

        // Re-check after the read: the metadata count is what HealthKit
        // promised, this is what it delivered.
        guard volts.count <= EcgIngestRequestDTO.maxSamples else {
            return .skipped(.tooManySamples)
        }
        guard let samples = EcgSampleScale.microvolts(fromVolts: volts) else {
            HLLog.healthKit.info("ECG recording skipped — a voltage reading is not expressible in microvolts")
            return .skipped(.unreadableSample)
        }

        let payload = EcgIngestRequestDTO(
            externalRecordingId: recording.id,
            recordedAt: recording.recordedAt,
            samplingFrequency: recording.samplingFrequency,
            samples: samples,
            lead: recording.lead,
            averageHeartRate: recording.averageHeartRate,
            classification: recording.classification
        )

        do {
            let response = try await repo.uploadRecording(payload, requiring: authLease)
            let status = response.status.rawValue
            // M-7 reviewed: the server's own status word (`inserted` / `updated`
            // / `duplicate`). Deliberately NOT the row id and NOT the recording
            // id — an operator needs to know the sweep worked, not which strip.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.info("ECG upload \(status, privacy: .public)")
            // #115 · 1.7 — a status word this build does not know does not
            // confirm storage. Same disposition an unreadable answer had
            // before the enum became tolerant: hold the anchor and retry.
            guard response.status.isConfirmedStored else { return .halted(.transport) }
            return .accepted(response.status)
        } catch let HLError.rateLimited(retryAfter) {
            // The wait the server named, so the loop above can sit it out
            // and re-send this same recording instead of restarting the sweep.
            pacer.recordRateLimit(retryAfter: retryAfter, now: clock())
            return .halted(.rateLimited)
        } catch {
            return Self.disposition(for: error)
        }
    }

    /// The four error classes, named once.
    ///
    /// `nonisolated static` + pure so the classification can be tested directly
    /// alongside the end-to-end `MockURLProtocol` runs.
    nonisolated static func disposition(for error: any Error) -> RecordingOutcome {
        guard let hlError = error as? HLError else {
            // An unmapped error is not understood well enough to be called
            // permanent. Treat it as transport: hold the cursor and retry.
            return .halted(.transport)
        }
        switch hlError {
        case .moduleDisabled, .aiUnavailable:
            return .halted(.gated)
        case .unauthorized, .accountDeletionPending:
            return .halted(.unauthorized)
        case .rateLimited:
            return .halted(.rateLimited)
        // An in-flight idempotency conflict is the server asking for
        // a later retry, which is exactly what holding the cursor does.
        case .network, .offline, .canceled, .serverNotConfigured, .idempotencyReplayInFlight:
            return .halted(.transport)
        case let .server(status, _, _):
            if status == 403 || status == 401 {
                // An untyped 403 (no recognised AI / module code) is still a
                // gate, not a failure.
                return .halted(status == 401 ? .unauthorized : .gated)
            }
            if status == 429 { return .halted(.rateLimited) }
            if status >= 500 || status == 408 { return .halted(.transport) }
            // Every other 4xx — 400 / 404 / 409 / 413 and above all the 422 for
            // an unknown body field — means the request was understood and
            // refused. Replaying it would replay our own mistake.
            return .skipped(.rejectedByServer)
        case .decoding:
            // The write may well have landed; we simply could not read the
            // answer. Replaying is safe (the recording carries its identity),
            // but it is not a body problem — treat it as transport.
            return .halted(.transport)
        case .refusedWithReason, .writeConflictUnresolved, .notPersisted, .unknown:
            return .skipped(.rejectedByServer)
        // A sign-in refusal; it never answers a recording, but if it did, the
        // cursor waits like for any other gate.
        case .mfaEnrollmentRequired:
            return .halted(.gated)
        }
    }

    // MARK: - Anchor key

    private func anchorKey(for userID: String?) -> String {
        Self.anchorKeyPrefix + HealthKitBackfillWindowStore.partitionToken(for: userID)
    }

    private func anchorKey() -> String {
        anchorKey(for: keychain.getString(forKey: KeychainKey.userID))
    }

    /// Capture owner and bearer before the first suspension. Equality against
    /// the live Keychain pair is the credential-generation check: logout,
    /// token replacement, and A→B→A all permanently invalidate this sweep.
    private func captureAuthenticationLease() -> EcgUploadAuthenticationLease? {
        let owner = Self.canonicalAuthenticationValue(
            keychain.getString(forKey: KeychainKey.userID)
        )
        let bearer = Self.canonicalAuthenticationValue(
            keychain.getString(forKey: KeychainKey.authToken)
        )
        guard !owner.isEmpty, !bearer.isEmpty else { return nil }
        return EcgUploadAuthenticationLease(
            ownerUserID: owner,
            bearerToken: bearer,
            isCurrent: { [keychain] in
                Self.canonicalAuthenticationValue(
                    keychain.getString(forKey: KeychainKey.userID)
                ) == owner
                    && Self.canonicalAuthenticationValue(
                        keychain.getString(forKey: KeychainKey.authToken)
                    ) == bearer
            }
        )
    }

    private nonisolated static func canonicalAuthenticationValue(_ value: String?) -> String {
        value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

extension EcgSyncCoordinator {
    /// Runs one sweep as work this coordinator **owns**, so a teardown can
    /// cancel and drain it rather than race it.
    ///
    /// The unregistered `sync()` remains for direct drives (the suites call it);
    /// every wake path reaches ECG through `triggerEcgSync()`, which is what
    /// makes the reset's drain a statement about production rather than a hope.
    func runOwnedSweep() async -> EcgSyncSummary {
        let id = UUID()
        let task = Task { await self.sync() }
        ownedSweeps[id] = task
        let summary = await task.value
        ownedSweeps[id] = nil
        return summary
    }
}
