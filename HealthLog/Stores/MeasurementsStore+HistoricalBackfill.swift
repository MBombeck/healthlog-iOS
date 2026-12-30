import Foundation

/// One-shot historical backfill of server-origin
/// measurements into Apple Health.
///
/// **Why this exists.** The b198 latest-page mirror
/// (`HealthKitService.mirrorServerMeasurements`, hooked into the SWR `.fresh`
/// arm of `MeasurementsStore.load`) only ever sees the newest 400-row page.
/// Server-origin history that predates the app install — or that is simply
/// older than the current page (Withings device imports, file imports) — never
/// reaches Apple Health. A user who connects Withings expects their FULL history
/// in Apple Health. This pass walks the server's full per-kind history for the
/// mirror-eligible sources and hands each page to the SAME mirror primitive, so
/// every anti-duplicate / idempotency / share-auth invariant is reused verbatim.
///
/// **Invariants reused from the b198 mirror (no reinvention):**
/// - Source whitelist `.withings` / `.import_` / `.manual` — via the shared
///   `MeasurementSource.serverMirrorEligible` policy the mirror also reads.
///   MIRROR (1.5): against server 1.46.0+ the walk asks for the rows the server
///   marks (`appleHealthMirror=true`), and the mirror decides per row by that
///   flag, falling back to the source rule only where the key is missing.
/// - `HKMetadataKeyExternalUUID = measurement.id` on every sample (anti-dup;
///   the read foreign-filter drops it on read-back → no echo loop).
/// - Per-sample `existsInHealth` externalUUID probe (skips what the latest-page
///   mirror — or a prior partial backfill — already wrote).
/// - Per-write-type share-authorization gate (skips unauthorized types, never
///   fails the whole pass).
/// All of the above live INSIDE `mirrorServerMeasurements`; this driver only
/// supplies the full-history input set and the run-once gate.
///
/// **Paint-safety.** Kicked off as retained utility work after the first authed
/// SWR `.fresh` settles; the full-history walk never gates launch or first paint.
public extension MeasurementsStore {
    /// UserDefaults key prefix for the run-once markers: one per account AND
    /// kind. The value is the completed schema version (an `Int`), so a later
    /// change can bump `historicalBackfillSchemaVersion` to run once more.
    ///
    /// Per kind, because the mirror skips a kind it may not write without a
    /// word. The single mark per account it replaces was set the first time the
    /// list loaded, also when Apple Health was still on "later", and the history
    /// never followed. That old mark does not say what could be written, so it
    /// counts for nothing: an existing account walks each allowed kind once
    /// more, and the mirror skips every reading it finds.
    private static var historicalBackfillKeyPrefix: String {
        "hl.healthkit.historicalBackfill.v."
    }

    /// Schema version of the backfill. The run-once marker stores the version
    /// that last completed; the gate re-runs whenever the stored value is below
    /// this. Bump to force a one-shot re-run (e.g. when a new mirror-writable
    /// kind is added to `MetricKind.serverMirrorWritableKinds`).
    ///
    /// v2: `.manual` joined the mirror's source policy, so a
    /// user whose v1 pass already completed re-runs once to pick up manual
    /// rows typed on the web or another device. The mirror's dedup keeps the
    /// rows this app already wrote at create-time out of the second pass.
    private static var historicalBackfillSchemaVersion: Int {
        2
    }

    /// **v3.** Against a server known to
    /// be 1.46.0 or later the pass pages `?type=…&appleHealthMirror=true` per
    /// mirror-writable kind instead of one fetch per source, so it also reaches
    /// EXTERNAL readings from a token the person switched on. It runs once more
    /// after the update (a 1.4.1 install has v2 stored) and then never again
    /// for that account. Against an older or unknown server the target stays
    /// v2: the per-source walk, exactly as in 1.4, and a v2 already done is not
    /// repeated. Every row still goes through the mirror's own decision and
    /// both duplicate probes, so the rows v2 already wrote are skipped.
    private static var serverFlagBackfillSchemaVersion: Int {
        3
    }

    /// The version this account's pass should reach against this server.
    private func historicalBackfillTarget() -> (version: Int, usesServerFlag: Bool) {
        let usesServerFlag = KnownServerVersion.isAtLeast(
            Measurement.appleHealthMirrorMinimumServerVersion,
            defaults: serverVersionDefaults
        )
        return usesServerFlag
            ? (Self.serverFlagBackfillSchemaVersion, true)
            : (Self.historicalBackfillSchemaVersion, false)
    }

    /// Builds a marker from the owner captured before the task's first await.
    /// The live user provider is never consulted by suspended backfill work.
    private static func historicalBackfillMarkerKey(kind: MetricKind, ownerID: String) -> String {
        historicalBackfillKeyPrefix + "kind." + kind.rawValue + "." + backfillPartitionToken(for: ownerID)
    }

    /// The kinds whose history has not been through for this account.
    private func kindsOwingHistory(ownerID: String, target: Int) -> Set<MetricKind> {
        // `integer(forKey:)` returns 0 for an absent key: below v1, so due.
        MetricKind.serverMirrorWritableKinds.filter {
            let key = Self.historicalBackfillMarkerKey(kind: $0, ownerID: ownerID)
            return backfillDefaults.integer(forKey: key) < target && !HistoryMirrorRetry.waits(key, defaults: backfillDefaults)
        }
    }

    /// **Trigger.** Called from the SWR `.fresh` arm right after the latest-page
    /// mirror, when the app comes to the front and after an answered permission
    /// question. No-op when no kind owes its history. Otherwise retains exactly
    /// one utility task whose owner, kinds, and lease are immutable. It asks
    /// first which of the kinds may be written now; the others stay due, and
    /// nothing is fetched for them.
    func runHistoricalHealthKitBackfillIfNeeded(healthKit: AnyHealthKitWriter) {
        guard historicalBackfillTask == nil else { return }
        guard let lease = captureAuthenticatedSessionLease() else { return }
        let target = historicalBackfillTarget()
        let due = kindsOwingHistory(ownerID: lease.ownerID, target: target.version)
        guard !due.isEmpty else { return }

        let repo = repo
        let taskID = UUID()
        historicalBackfillTaskID = taskID
        historicalBackfillTask = Task(priority: .utility) { [weak self] in
            // A phone that is still filling up: nothing is fetched, all stays due.
            let isHeld = await (healthKit as? any HealthHistoryMirrorHolding)?.holdsHistoryMirror() == true
            let kinds = isHeld ? [] : await healthKit.writableKinds(among: due)
            let pass = if kinds.isEmpty {
                HistoryMirrorPass.owed
            } else {
                await Self.performHistoricalBackfill(
                    repo: repo,
                    healthKit: healthKit,
                    lease: lease,
                    usesServerFlag: target.usesServerFlag,
                    kinds: kinds
                )
            }
            self?.finishHistoricalBackfill(
                taskID: taskID,
                kinds: kinds,
                version: target.version,
                lease: lease,
                pass: pass
            )
        }
    }

    /// Test seam — the same gate + full-history walk the production trigger
    /// runs, but `await`-able inline so the suite can observe completion. The
    /// production path remains paint-safe; this awaits the exact retained task.
    func runHistoricalBackfillBodyForTesting(healthKit: AnyHealthKitWriter) async {
        runHistoricalHealthKitBackfillIfNeeded(healthKit: healthKit)
        await historicalBackfillTask?.value
    }

    private func finishHistoricalBackfill(
        taskID: UUID,
        kinds: Set<MetricKind>,
        version: Int,
        lease: AuthenticatedSessionLease,
        pass: HistoryMirrorPass
    ) {
        defer {
            if historicalBackfillTaskID == taskID {
                historicalBackfillTask = nil
                historicalBackfillTaskID = nil
            }
        }
        guard historicalBackfillTaskID == taskID,
              pass != .owed,
              authenticatedEffectIsCurrent(lease) else { return }
        for kind in kinds {
            let key = Self.historicalBackfillMarkerKey(kind: kind, ownerID: lease.ownerID)
            // A save that fails without a reason in sight is tried again on
            // other days, not for ever.
            if pass == .saveFailed, HistoryMirrorRetry.noteFailure(key, defaults: backfillDefaults) { continue }
            backfillDefaults.set(version, forKey: key)
            HistoryMirrorRetry.clear(key, defaults: backfillDefaults)
        }
    }

    /// Idempotently cancels and awaits the exact work handles retained by this
    /// store. Plan 06-05 calls this only after invalidating the shared registry,
    /// so no replacement session can enter while draining.
    func cancelAndDrainAuthenticatedWork() async {
        let hydration = seriesHydrationTask
        let latestMirror = latestPageMirrorTask
        let backfill = historicalBackfillTask

        hydration?.cancel()
        latestMirror?.cancel()
        backfill?.cancel()

        await hydration?.value
        await latestMirror?.value
        await backfill?.value
    }

    /// Walks the full server history for every mirror-writable kind × eligible
    /// source and hands the collected rows to the b198 mirror. The caller flips
    /// the run-once marker on `.done`; `.owed` leaves it unset so the next
    /// eligible launch retries (the mirror is idempotent, so a partial pass is
    /// safe), and `.saveFailed` does so a limited number of times.
    /// `nonisolated static` — runs entirely off the main actor on the detached
    /// task; takes no non-Sendable state.
    internal nonisolated static func performHistoricalBackfill(
        repo: MeasurementsRepository,
        healthKit: AnyHealthKitWriter,
        lease: AuthenticatedSessionLease,
        usesServerFlag: Bool = false,
        kinds: Set<MetricKind> = MetricKind.serverMirrorWritableKinds
    ) async -> HistoryMirrorPass {
        var history: [Measurement] = []
        var fetchedKindCount = 0
        do {
            for kind in kinds.sorted(by: { $0.rawValue < $1.rawValue }) {
                var kindHadRows = false
                // MIRROR (1.5) — v3: one flag-filtered walk per kind; v2: one
                // fetch per eligible source.
                let fetches: [MeasurementSource?] = usesServerFlag ? [nil] : MeasurementSource.serverMirrorEligible
                for source in fetches {
                    try lease.requireCurrent()
                    let rows: [Measurement] = if let source {
                        try await repo.historyForBackfill(kind: kind, source: source)
                    } else {
                        try await repo.historyForMirrorBackfill(kind: kind)
                    }
                    try lease.requireCurrent()
                    if !rows.isEmpty {
                        history.append(contentsOf: rows)
                        kindHadRows = true
                    }
                }
                if kindHadRows { fetchedKindCount += 1 }
            }
        } catch is CancellationError {
            return .owed
        } catch {
            guard lease.isCurrent else { return .owed }
            // A fetch failed — still owed, so the marker stays unset and the
            // next eligible launch retries. The mirror is idempotent, so any rows
            // already written this pass are skipped on the retry. Localized error
            // only, no PHI.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.warning(
                "HK historical-backfill abgebrochen (Server-Fetch): \(error.localizedDescription, privacy: .public)"
            )
            return .owed
        }

        let eligibleCount = history.count
        // The mirror applies the source whitelist + per-sample externalUUID
        // existence probe + share-auth gate + batched save. It never throws into
        // the caller (logs internally), so a clean fetch pass is the success
        // condition for the run-once flip.
        do {
            try lease.requireCurrent()
            let outcome = if let writer = healthKit as? any BoundedServerMirrorWriting {
                await writer.mirrorServerMeasurements(history, rowLimit: .max, isExpired: { false })
            } else {
                await ServerMirrorWriteOutcome(decided: healthKit.mirrorServerMeasurements(history))
            }
            try lease.requireCurrent()
            // The person's direction was not known, or the save failed for a
            // reason that passes: stay due.
            guard outcome.decided, !outcome.stopped, !outcome.failureIsTemporary else { return .owed }
            guard !outcome.saveFailed else { return .saveFailed }
        } catch {
            return .owed
        }

        // Counts only — operator-grade, no PHI. (M = eligible historical rows
        // gathered; K = kinds that had ≥1 such row. The actual written count is
        // logged inside the mirror, since it knows the post-probe delta.)
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.healthKit.info(
            "HK historical-backfill abgeschlossen: \(eligibleCount, privacy: .public) infrage kommende Verlaufs-Messung(en) über \(fetchedKindCount, privacy: .public) Art(en) gespiegelt."
        )
        return .done
    }

    /// Per-user partition token for the run-once marker key. Mirrors the
    /// `HealthKitService.partitionToken` shape (strict `[A-Za-z0-9_-]` allowlist,
    /// 64-char cap, `_anonymous` fallback) so the marker partitions exactly like
    /// the HK anchors. Re-implemented platform-free here so the store stays
    /// buildable without the HealthKit framework (tests).
    nonisolated static func backfillPartitionToken(for userId: String?) -> String {
        guard let raw = userId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "_anonymous"
        }
        let filtered = raw.unicodeScalars.lazy.filter { scalar in
            (scalar.value >= 0x30 && scalar.value <= 0x39) // 0-9
                || (scalar.value >= 0x41 && scalar.value <= 0x5A) // A-Z
                || (scalar.value >= 0x61 && scalar.value <= 0x7A) // a-z
                || scalar.value == 0x5F // _
                || scalar.value == 0x2D // -
        }
        let sanitized = String(String.UnicodeScalarView(filtered))
        guard !sanitized.isEmpty else { return "_anonymous" }
        return String(sanitized.prefix(64))
    }
}

/// How one walk through the history ended.
enum HistoryMirrorPass: Equatable, Sendable {
    case done
    case owed
    case saveFailed
}

/// The limit on a history whose save keeps failing: a day between two tries,
/// and after ``maxTries`` it counts as done. The newest page is mirrored on
/// every load all the same.
enum HistoryMirrorRetry {
    static let maxTries = 5
    static let pause: TimeInterval = 24 * 60 * 60

    private static func failures(_ key: String, _ defaults: UserDefaults) -> [Double] {
        defaults.array(forKey: key + ".failed") as? [Double] ?? []
    }

    static func waits(_ key: String, defaults: UserDefaults, now: Date = .now) -> Bool {
        guard let last = failures(key, defaults).last else { return false }
        return (0 ..< pause).contains(now.timeIntervalSince1970 - last)
    }

    /// Whether another try is left.
    static func noteFailure(_ key: String, defaults: UserDefaults, now: Date = .now) -> Bool {
        let all = failures(key, defaults) + [now.timeIntervalSince1970]
        defaults.set(all, forKey: key + ".failed")
        return all.count < maxTries
    }

    static func clear(_ key: String, defaults: UserDefaults) {
        defaults.removeObject(forKey: key + ".failed")
    }
}

// MARK: - What was changed or deleted elsewhere

/// Readings deleted on the web or another device, and older ones changed there,
/// for the copies in Apple Health.
///
/// The measurement list cannot tell: a deleted reading is simply not on it, and
/// a reading from last year is on no page. The server keeps a list of what
/// changed; this reads on from where it stopped last time. The first time it
/// only notes "from now on", so an account's whole history is never pulled, and
/// what was deleted elsewhere before that stays as it is.
extension MeasurementsStore {
    private static var changesCursorKeyPrefix: String {
        "hl.healthkit.serverMirror.changes.v1."
    }

    /// Pages one visit reads at most; the next one goes on from there.
    private static var changesPageLimit: Int {
        10
    }

    func followServerChanges(healthKit: AnyHealthKitWriter, lease: AuthenticatedSessionLease) async {
        guard let copies = healthKit as? any ServerDeletionMirroring, !DemoMode.isActive,
              KnownServerVersion.isAtLeast(
                  MeasurementsRepository.changesFromNowMinimumServerVersion,
                  defaults: serverVersionDefaults
              ),
              await !healthKit.writableKinds(among: MetricKind.serverMirrorWritableKinds).isEmpty else { return }
        let key = Self.changesCursorKeyPrefix + Self.backfillPartitionToken(for: lease.ownerID)
        // On a new phone the mirror leaves out what is older than it
        // (``HealthMirrorDeviceHold``) and says nothing. From the first page with
        // a changed reading on the place stays, so the page comes again after the
        // week; deletions are followed all the same.
        let isWaiting = await (healthKit as? any HealthHistoryMirrorHolding)?.holdsHistoryMirror() ?? false
        var place = backfillDefaults.string(forKey: key)
        var keepsPlace = false
        for _ in 0 ..< Self.changesPageLimit {
            guard let page = try? await repo.measurementChanges(after: place),
                  !Task.isCancelled, authenticatedEffectIsCurrent(lease) else { return }
            if page.cursorExpired {
                // Start over from now. Nothing is removed on a guess.
                backfillDefaults.removeObject(forKey: key)
                place = nil
                keepsPlace = false
                continue
            }
            if !page.deletedIDs.isEmpty {
                let ids = page.deletedIDs
                HealthKitCopyEditQueue.shared.enqueue { await copies.removeOwnCopies(serverIDs: ids) }
                // The place is only noted once the removal is done or kept for later.
                await HealthKitCopyEditQueue.shared.drain()
            }
            if !page.changed.isEmpty {
                // Still owed: the next visit reads this page again.
                guard await healthKit.mirrorServerMeasurements(page.changed) else { return }
                if isWaiting { keepsPlace = true }
            }
            guard let cursor = page.cursor, authenticatedEffectIsCurrent(lease) else { return }
            place = cursor
            if !keepsPlace { backfillDefaults.set(cursor, forKey: key) }
            guard page.hasMore else { return }
        }
    }
}
