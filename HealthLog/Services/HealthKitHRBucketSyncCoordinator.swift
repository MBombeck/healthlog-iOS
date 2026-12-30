import Foundation
import Synchronization
#if canImport(HealthKit)
    import HealthKit
#endif

/// Platform-agnostic seam for the 10-minute-HR-bucket coordinator. Lives outside
/// the `#if canImport(HealthKit)` block so `AppContainer` can hold a
/// `HealthKitHRBucketSyncing?` slot without the HealthLogCore (HK-free) build
/// breaking.
public protocol HealthKitHRBucketSyncing: AnyObject, Sendable {
    /// One sweep, awaited — the orchestrated `heartRateBuckets` capability.
    /// `lookbackHours` is kept for the call site's budget vocabulary; the
    /// sweep's reach is decided by the per-day ledger, not by it.
    func triggerHRBucketSync(lookbackHours: Int) async

    /// The same sweep for a caller with a window. When `isExpired`
    /// turns true while the caller waits (a background grant running out),
    /// the sweep is abandoned and its HealthKit query stopped, so iOS never
    /// suspends the app on a query nobody will collect.
    func triggerHRBucketSync(lookbackHours: Int, isExpired: @escaping @Sendable () -> Bool) async

    /// Fire-and-forget sweep request, issued whenever the per-sample
    /// path hands heart rate to the bucket path. Runs in its own task, so a
    /// foreground pass that is cancelled at its deadline cannot take the
    /// sweep down with it; concurrent requests coalesce into one sweep.
    func requestHRBucketSweep()

    /// Returns once no sweep is running. A HealthKit delivery
    /// waits on it before it hands back its completion handler. Never
    /// longer than the sweep deadline, and not at all for a sweep already past
    /// it.
    func awaitHRBucketSweep() async
}

public extension HealthKitHRBucketSyncing {
    func awaitHRBucketSweep() async {}

    func triggerHRBucketSync(lookbackHours: Int, isExpired _: @escaping @Sendable () -> Bool) async {
        await triggerHRBucketSync(lookbackHours: lookbackHours)
    }
}

/// The HealthKit read the sweep depends on, behind a seam so the sweep's
/// day logic is testable without a health store.
public protocol HealthKitHRBucketReading: Sendable {
    func bucketRows(from: Date, to: Date) async throws -> [HealthKitHRBucketRow]

    /// How far back an empty window means "no pulse there".
    func readableWindow() async -> HealthReadWindow

    /// Whether Apple Health shows any pulse HealthLog did not write itself, at
    /// any time: the proof that reading is allowed.
    func showsForeignPulse() async -> Bool
}

public extension HealthKitHRBucketReading {
    func readableWindow() async -> HealthReadWindow {
        .unlimited
    }

    func showsForeignPulse() async -> Bool {
        false
    }
}

/// The heart-rate sweep this process is running right now, for
/// Sync Diagnostics ("läuft seit …") and the copied report. Process memory
/// only: a sweep of an earlier launch is gone with it.
struct HRBucketSweepActivity: Equatable, Sendable {
    let generation: UInt64
    let startedAt: Date

    /// Running longer than the deadline at `now`.
    func isOverdue(now: Date, deadline: TimeInterval = 120) -> Bool {
        now.timeIntervalSince(startedAt) >= deadline
    }
}

enum HRBucketSweepActivityBoard {
    private static let state = Mutex<(owner: ObjectIdentifier, activity: HRBucketSweepActivity)?>(nil)

    static func current() -> HRBucketSweepActivity? {
        state.withLock { $0?.activity }
    }

    static func begin(owner: ObjectIdentifier, generation: UInt64, startedAt: Date) {
        state.withLock { $0 = (owner, HRBucketSweepActivity(generation: generation, startedAt: startedAt)) }
    }

    /// Clears the board only for the run that is on it.
    static func end(owner: ObjectIdentifier, generation: UInt64) {
        state.withLock { value in
            if value?.owner == owner, value?.activity.generation == generation { value = nil }
        }
    }
}

#if canImport(HealthKit)

    extension HealthKitHRBucketService: HealthKitHRBucketReading {}

    /// Coordinator for the 10-minute-HR-bucket upload path.
    ///
    /// **Per-day exclusivity (the invariant):** a bucket is emitted ONLY for a
    /// UTC day that ``HRUploadModeSchedule/mode(at:userId:now:defaults:)`` puts
    /// in the bucket regime AND that the per-sample path has not claimed as a
    /// raw-fallback day (``HRBucketSyncLedger/rawDays``). The per-sample path
    /// drops a sample only for days the bucket path owns (``HRBucketRawGate``),
    /// so no UTC day carries both shapes.
    ///
    /// **No day in neither shape:** the sweep's reach is a set of days,
    /// not a cursor. Every bucket-regime day since the cutover (at most
    /// ``backfillDays`` back) that is not settled is read again: today and
    /// yesterday on every sweep, older days until one successful sweep has
    /// read them in full, and any settled day the per-sample path saw a late
    /// sample for. Only buckets whose accepted fingerprint changed are posted,
    /// one request per day, so the acceptance gate names the day that failed.
    ///
    /// **Gating order** (cheapest first): share-auth, cutover not
    /// reached. Every gate records its name in the ledger
    /// (Sync Diagnostics) and logs it at `.notice`.
    ///
    /// **Completed buckets only:** the query window ends at the start of the
    /// CURRENT UTC 10-minute bucket (exclusive), so the in-progress bucket is
    /// never uploaded until it closes.
    public actor HealthKitHRBucketSyncCoordinator {
        private let service: any HealthKitHRBucketReading
        private let uploader: MeasurementBatchUploader
        /// Takes back a window whose pulse was deleted in Apple Health.
        private let deletions: (any MeasurementDeletionReconciler)?
        private let keychain: KeychainStoring
        private let clock: @Sendable () -> Date
        /// `UserDefaults` is not `Sendable`, so it is injected behind a
        /// `@Sendable` provider closure rather than stored directly — this keeps
        /// the actor's stored state Sendable and lets tests pin an isolated suite
        /// without the init crossing an isolation boundary with a non-Sendable
        /// value. The closure is invoked lazily inside the actor.
        private let defaultsProvider: @Sendable () -> UserDefaults
        /// Which windows this very device sent.
        private let sentHere: DayTotalLedger

        /// The sweep in flight, shared by every caller that arrives meanwhile.
        private var running: Run?
        /// A request arrived while a sweep was running; run once more after it.
        private var rerunRequested = false
        /// Numbers every run. A run whose number is no longer ``running``'s
        /// was abandoned: whatever it still gets back writes nothing.
        private var generation: UInt64 = 0
        /// How long one sweep may run before a request abandons it, and the
        /// longest any caller waits for it.
        let staleAfter: TimeInterval

        private struct Run {
            let task: Task<Int, Never>
            let generation: UInt64
            /// Start of the sweep the run is in now (a rerun restarts it).
            var sweepStartedAt: Date
        }

        /// Two minutes: twice the HealthKit query's own limit, far
        /// above a healthy sweep (seconds), far below "until the app is
        /// restarted".
        public static let defaultStaleAfter: TimeInterval = 120

        private var defaults: UserDefaults {
            defaultsProvider()
        }

        static let lastBucketDefaultsKeyPrefix = HRBucketCutoverStore.lastBucketDefaultsKeyPrefix

        /// How far back a sweep may reach for a day that never got buckets.
        /// One-time cost after an update from a build that lost days:
        /// at most ~144 rows per day, one request per day.
        static let backfillDays = HRBucketSyncLedger.sweepReach

        /// Days still open for corrections: today and yesterday (UTC). They are
        /// re-read on every sweep; older days settle after one complete read.
        static let openDays = 2

        public init(
            service: any HealthKitHRBucketReading,
            uploader: MeasurementBatchUploader,
            deletions: (any MeasurementDeletionReconciler)? = nil,
            keychain: KeychainStoring,
            clock: @escaping @Sendable () -> Date = { Date() },
            defaultsProvider: @escaping @Sendable () -> UserDefaults = { .standard },
            staleAfter: TimeInterval = HealthKitHRBucketSyncCoordinator.defaultStaleAfter,
            sentHere: DayTotalLedger = .shared
        ) {
            self.service = service
            self.uploader = uploader
            self.deletions = deletions
            self.keychain = keychain
            self.clock = clock
            self.defaultsProvider = defaultsProvider
            self.staleAfter = staleAfter
            self.sentHere = sentHere
        }

        /// The UTC days one sweep reads, ascending.
        ///
        /// Bucket-regime days from `max(cutover day, today - backfillDays)`
        /// through today, minus raw-fallback days, minus settled days that are
        /// neither open nor dirty nor waiting for a deletion to go out.
        nonisolated static func sweepDays(
            cutover: Date,
            now: Date,
            ledger: HRBucketSyncLedger,
            isBucketDay: (Int) -> Bool
        ) -> [Int] {
            let today = HRBucketSyncLedger.day(of: now)
            let first = max(HRBucketSyncLedger.day(of: cutover), today - backfillDays)
            guard first <= today else { return [] }
            return (first ... today).filter { day in
                guard !ledger.rawDays.contains(day), isBucketDay(day) else { return false }
                let open = day > today - openDays
                return open || ledger.dirtyDays.contains(day) || ledger.deletionDays.contains(day)
                    || !ledger.settledDays.contains(day)
            }
        }

        /// Runs one sweep, joining a sweep already in flight. Returns the number
        /// of buckets the server accepted (0 when a gate suppressed the run,
        /// when the caller stopped waiting, or when the sweep was abandoned).
        ///
        /// **SYNC-HR (#159 / HealthLog#1326):** a sweep older than
        /// ``staleAfter`` is abandoned by the next request, which starts a new
        /// one. No caller waits past the sweep's deadline, and a caller whose
        /// `isExpired` turns true abandons the sweep it waits for.
        @discardableResult
        public func sync(
            lookbackHours _: Int = 48,
            isExpired: @escaping @Sendable () -> Bool = { false }
        ) async -> Int {
            let run: Run
            if let current = running, !isStale(current) {
                rerunRequested = true
                run = current
            } else {
                if let stale = running { abandon(stale, reason: "stuck") }
                run = start()
            }
            switch await BoundedWait.value(of: run.task, limit: remainingWait(for: run), isExpired: isExpired) {
            case let .finished(accepted):
                return accepted
            case .expired:
                if running?.generation == run.generation { abandon(run, reason: "window closed") }
                return 0
            case .timedOut, .cancelled:
                // Past the deadline the next request abandons it; a caller
                // that went away leaves it to the others.
                return 0
            }
        }

        private func start() -> Run {
            generation &+= 1
            let id = generation
            rerunRequested = false
            let run = Run(task: Task { await self.drain(generation: id) }, generation: id, sweepStartedAt: clock())
            running = run
            HRBucketSweepActivityBoard.begin(owner: ObjectIdentifier(self), generation: id, startedAt: run.sweepStartedAt)
            return run
        }

        /// The body of one run: a sweep, and one more for every request that
        /// arrived meanwhile, until the run is abandoned.
        private func drain(generation id: UInt64) async -> Int {
            var total = 0
            var rerun = false
            repeat {
                rerunRequested = false
                if rerun, isCurrent(id) {
                    let now = clock()
                    running?.sweepStartedAt = now
                    HRBucketSweepActivityBoard.begin(owner: ObjectIdentifier(self), generation: id, startedAt: now)
                }
                rerun = true
                total += await sweepOnce(generation: id)
            } while rerunRequested && isCurrent(id) && !Task.isCancelled
            if isCurrent(id) {
                running = nil
                HRBucketSweepActivityBoard.end(owner: ObjectIdentifier(self), generation: id)
            }
            return total
        }

        private func isCurrent(_ id: UInt64) -> Bool {
            running?.generation == id
        }

        private func isStale(_ run: Run) -> Bool {
            clock().timeIntervalSince(run.sweepStartedAt) >= staleAfter
        }

        private func remainingWait(for run: Run) -> Duration {
            .seconds(max(0, staleAfter - clock().timeIntervalSince(run.sweepStartedAt)))
        }

        /// Gives up on `run`: cancels it (which stops its HealthKit query) and
        /// frees the slot. What the run still gets back writes nothing.
        private func abandon(_ run: Run, reason: StaticString) {
            let age = Int(clock().timeIntervalSince(run.sweepStartedAt))
            run.task.cancel()
            running = nil
            rerunRequested = false
            HRBucketSweepActivityBoard.end(owner: ObjectIdentifier(self), generation: run.generation)
            // Generation and age are counts; the reason a fixed literal.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.error(
                "HR-BUCKET sweep \(run.generation, privacy: .public) abandoned after \(age, privacy: .public)s: \(reason.description, privacy: .public)"
            )
        }

        // MARK: - One sweep

        private func sweepOnce(generation id: UInt64) async -> Int {
            let startedAt = clock()
            let userID = keychain.getString(forKey: KeychainKey.userID)
            // Gate 2 — share-auth: no token, no upload (mirrors the rest of the
            // server-bound HK path; a missing bearer means we are pre-login).
            guard keychain.getString(forKey: KeychainKey.authToken)?.isEmpty == false else {
                return finish(.noAuthToken, userID: userID, startedAt: startedAt)
            }
            let now = startedAt
            let defaults = defaults
            if let reset = HealthDataResetResync.owed(by: .heartRateBuckets, ownerID: userID, defaults: defaults) {
                HRBucketSyncLedgerStore.update(userId: userID, defaults: defaults, now: now) {
                    $0.startOver(today: HRBucketSyncLedger.day(of: now))
                }
                sentHere.forget(ownerID: userID, families: [.pulse])
                reset.settle()
            }
            // Arm + read the cutover boundary (per-day exclusivity anchor).
            let cutover = HRBucketCutoverStore.cutover(userId: userID, now: now, defaults: defaults)
            // End at the start of the CURRENT UTC 10-minute bucket — never
            // upload the in-progress bucket.
            let currentBucketStart = HealthKitHRBucketRow.flooredToUTCTenMinutes(now)
            // Gate 3 — no closed bucket on-or-after the cutover yet.
            guard currentBucketStart > cutover else {
                return finish(.cutoverPending, userID: userID, startedAt: startedAt)
            }

            let ledger = HRBucketSyncLedgerStore.load(userId: userID, defaults: defaults)
            let days = Self.sweepDays(cutover: cutover, now: now, ledger: ledger) { day in
                HRUploadModeSchedule.mode(
                    at: HRBucketSyncLedger.start(ofDay: day),
                    userId: userID,
                    now: now,
                    defaults: defaults
                ) == .buckets
            }
            guard let firstDay = days.first else {
                return finish(.upToDate, userID: userID, startedAt: startedAt)
            }

            let rows: [HealthKitHRBucketRow]
            do {
                let from = max(HRBucketSyncLedger.start(ofDay: firstDay), cutover)
                rows = try await service.bucketRows(from: from, to: currentBucketStart)
            } catch {
                // An abandoned run's query was stopped on purpose: nothing to
                // record, the run that replaced it records its own outcome.
                guard isCurrent(id) else { return 0 }
                let gate: HRBucketGate = Self.isHealthDataLocked(error) ? .healthDataLocked : .queryFailed
                if error is HealthKitQueryTimedOut {
                    HLLog.healthKit.error("HR-BUCKET statistics query timed out and was stopped")
                }
                return finish(gate, userID: userID, startedAt: startedAt)
            }
            // A late answer to an abandoned run changes nothing.
            guard isCurrent(id), !Task.isCancelled else { return 0 }

            let byDay = Dictionary(grouping: rows.filter { $0.bucketStartUTC >= cutover && $0.bucketStartUTC < currentBucketStart }) {
                HRBucketSyncLedger.day(of: $0.bucketStartUTC)
            }
            var progress = SweepProgress()
            if await !clearEmptied(
                days, rows: byDay, between: cutover, and: currentBucketStart, userID: userID, now: now, generation: id
            ) {
                progress.failure = .uploadDeferred
            }
            for day in days {
                guard isCurrent(id), !Task.isCancelled else { return progress.accepted }
                await sweep(day: day, rows: byDay[day] ?? [], userID: userID, now: now, generation: id, progress: &progress)
            }
            guard isCurrent(id) else { return progress.accepted }
            return finish(progress, userID: userID, startedAt: startedAt, dayCount: days.count)
        }

        /// What one sweep achieved across its days.
        private struct SweepProgress {
            var accepted = 0
            var failure: HRBucketGate?
        }

        /// Posts one day's new or changed buckets and settles the day when it is
        /// closed and fully read.
        private func sweep(
            day: Int,
            rows: [HealthKitHRBucketRow],
            userID: String?,
            now: Date,
            generation id: UInt64,
            progress: inout SweepProgress
        ) async {
            let defaults = defaults
            // The per-sample path may have claimed the day since the sweep
            // began. #20 (bughunt 12/2026) — from here until the day is booked
            // it cannot: the claim holds the per-sample path off the day, so
            // the server never gets raw rows and buckets for it.
            guard HRBucketSyncLedgerStore.reserve(day: day, userId: userID, defaults: defaults, now: now) else { return }
            defer { HRBucketSyncLedgerStore.release(day: day, userId: userID, defaults: defaults, now: now) }
            let ledger = HRBucketSyncLedgerStore.load(userId: userID, defaults: defaults)
            let known = ledger.accepted[day] ?? [:]
            let changed = rows.filter { known[HRBucketSyncLedger.slot(of: $0.bucketStartUTC)] != HRBucketSyncLedger.fingerprint($0) }
            if !changed.isEmpty {
                sentHere.notePulse(changed.map(\.bucketStartUTC), day: day, ownerID: userID, now: now)
                do {
                    try await uploader.upload(changed.map {
                        HealthKitStatsComputedAt.stamp(Self.entry(for: $0), computedAt: now, defaults: defaults)
                    })
                } catch {
                    guard isCurrent(id) else { return }
                    let gate: HRBucketGate = Self.isTransient(error) ? .uploadDeferred : .uploadFailed
                    if progress.failure != .uploadFailed { progress.failure = gate }
                    // Gate name and the error's type only: a message with any
                    // `.private` part is redacted whole on a tester's device.
                    let errorType = String(describing: type(of: error))
                    HLLog.healthKit
                        .error("HR-BUCKET upload failed — gate=\(gate.rawValue, privacy: .public) error=\(errorType, privacy: .public)")
                    return
                }
                // Posted, but the run was abandoned meanwhile: the server rows
                // are idempotent, the run that replaced it posts them again.
                guard isCurrent(id) else { return }
                progress.accepted += changed.count
                // The persistent per-type record Sync Diagnostics shows.
                HealthKitStatsUploadLogStore.recordUpload(
                    identifier: HealthKitHRBucketRow.hkIdentifier,
                    count: changed.count,
                    trigger: SyncTriggerContext.shared.current,
                    at: now,
                    ownerID: userID,
                    defaults: defaults
                )
            }
            let today = HRBucketSyncLedger.day(of: now)
            HRBucketSyncLedgerStore.update(userId: userID, defaults: defaults, now: now) { ledger in
                if !changed.isEmpty {
                    ledger.bucketDays.insert(day)
                    var fingerprints = ledger.accepted[day] ?? [:]
                    for row in changed {
                        fingerprints[HRBucketSyncLedger.slot(of: row.bucketStartUTC)] = HRBucketSyncLedger.fingerprint(row)
                    }
                    ledger.accepted[day] = fingerprints
                    if let newest = changed.map(\.bucketStartUTC).max(),
                       newest > (ledger.lastAcceptedBucket ?? .distantPast)
                    {
                        ledger.lastAcceptedBucket = newest
                    }
                }
                if day <= today - Self.openDays {
                    ledger.settledDays.insert(day)
                    ledger.dirtyDays.remove(day)
                    ledger.accepted[day] = nil
                }
            }
            if !changed.isEmpty, let newest = changed.map(\.bucketStartUTC).max() {
                // Kept for ``HRBucketCutoverStore/cutover(userId:now:defaults:)``,
                // which re-arms a logged-out account on the cursor's day.
                let key = HRBucketCutoverStore.lastBucketKey(for: userID)
                if newest > (defaults.object(forKey: key) as? Date ?? .distantPast) {
                    defaults.set(newest, forKey: key)
                }
            }
        }

        // MARK: - Outcome

        private func finish(_ gate: HRBucketGate, userID: String?, startedAt: Date) -> Int {
            HRBucketSyncLedgerStore.update(userId: userID, defaults: defaults, now: startedAt) { ledger in
                ledger.record(gate, at: startedAt)
                if gate.isSuccess {
                    ledger.lastSuccessAt = startedAt
                    if let owed = ledger.owedSince, owed <= startedAt { ledger.owedSince = nil }
                } else if gate == .queryFailed {
                    ledger.lastFailureAt = startedAt
                }
            }
            // A gate name — a fixed enum case. `.public` is correct here.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.notice("HR-BUCKET sweep — gate=\(gate.rawValue, privacy: .public) accepted=0")
            return 0
        }

        private func finish(_ progress: SweepProgress, userID: String?, startedAt: Date, dayCount: Int) -> Int {
            let gate = progress.failure ?? (progress.accepted > 0 ? .uploaded : .upToDate)
            HRBucketSyncLedgerStore.update(userId: userID, defaults: defaults, now: startedAt) { ledger in
                ledger.record(gate, at: startedAt, count: progress.accepted)
                switch gate {
                case .uploadFailed:
                    ledger.lastFailureAt = startedAt
                case .uploadDeferred:
                    break
                default:
                    ledger.lastSuccessAt = startedAt
                    if let owed = ledger.owedSince, owed <= startedAt { ledger.owedSince = nil }
                }
            }
            // Gate name and counts only — no value, date or account.
            HLLog.healthKit
                .notice(
                    "HR-BUCKET sweep — gate=\(gate.rawValue, privacy: .public) accepted=\(progress.accepted, privacy: .public) days=\(dayCount, privacy: .public)"
                )
            return progress.accepted
        }

        // MARK: - Helpers

        private static func entry(for row: HealthKitHRBucketRow) -> HealthKitBatchEntryDTO {
            HealthKitBatchEntryDTO(
                hkIdentifier: HealthKitHRBucketRow.hkIdentifier,
                value: row.averageBpm,
                valueMin: row.minBpm,
                valueMax: row.maxBpm,
                unit: HealthKitHRBucketRow.wireUnit,
                // startDate = bucket start; endDate = bucket end → measuredAt.
                startDate: row.bucketStartUTC,
                endDate: row.bucketEndUTC,
                externalId: row.externalId,
                externalSourceVersion: nil,
                deviceType: nil
            )
        }

        /// HealthKit answers a query on a locked device with
        /// `errorDatabaseInaccessible`. That is not the path failing; the next
        /// unlocked sweep reads the same days.
        nonisolated static func isHealthDataLocked(_ error: Error) -> Bool {
            (error as? HKError)?.code == .errorDatabaseInaccessible
        }

        /// Conditions the next sweep is expected to clear on its own. They do
        /// not mark the path failed; a path that stays stuck on them is caught
        /// by the starvation limit instead.
        nonisolated static func isTransient(_ error: Error) -> Bool {
            if error is CancellationError || error is URLError || error is BatchBackoffError {
                return true
            }
            if let error = error as? MeasurementUploadAuthenticationLease.ValidationError {
                return error == .staleAuthentication
            }
            if let error = error as? HLError {
                if case .canceled = error { return true }
                // Server 1.50: held until a second factor exists, not failed.
                if error == .mfaEnrollmentRequired { return true }
                return error.isRetriable
            }
            return false
        }

        static func lastBucketKey(for userID: String?) -> String {
            HRBucketCutoverStore.lastBucketKey(for: userID)
        }
    }

    // MARK: - Deletions

    extension HealthKitHRBucketSyncCoordinator {
        /// Per day the windows this device sent and Apple Health holds no pulse
        /// in any more; `nil` while the readable window is unknown.
        private func emptiedWindows(
            _ days: [Int],
            rows: [Int: [HealthKitHRBucketRow]],
            sent: [Int: HRBucketWindowSet],
            deletionsReported: Int,
            between cutover: Date,
            and end: Date
        ) async -> [Int: [Date]]? {
            let window = await service.readableWindow()
            guard window != .unknown else { return nil }
            // Only pulse of another source proves that reading is allowed. Rows
            // alone do not: HealthLog writes pulse itself, and an app sees its
            // own samples without the permission. Unproven, a deletion speaks
            // for as many windows as samples were deleted.
            let canRead = await service.showsForeignPulse()
            var emptied: [Int: [Date]] = [:]
            for day in days {
                let present = Set((rows[day] ?? []).map(\.bucketStartUTC))
                guard let sent = sent[day] else { continue }
                emptied[day] = (0 ..< HRBucketWindowSet.windowsPerDay)
                    .map { HRBucketSyncLedger.start(ofDay: day).addingTimeInterval(Double($0) * HealthKitHRBucketRow.bucketSeconds) }
                    .filter { start in
                        let bucketEnd = start.addingTimeInterval(HealthKitHRBucketRow.bucketSeconds)
                        return start >= cutover && bucketEnd <= end && !present.contains(start) && sent.contains(start)
                            && !window.hidesAbsence(endingAt: bucketEnd)
                    }
            }
            let isProven = canRead || emptied.values.reduce(0) { $0 + $1.count } <= deletionsReported
            return isProven ? emptied : [:]
        }

        /// After a deletion in Apple Health: takes the windows back that the
        /// server has and that now read empty. `false` when they are still owed;
        /// the days stay marked and the next sweep tries again.
        private func clearEmptied(
            _ days: [Int],
            rows: [Int: [HealthKitHRBucketRow]],
            between cutover: Date,
            and end: Date,
            userID: String?,
            now: Date,
            generation id: UInt64
        ) async -> Bool {
            let defaults = defaults
            let ledger = HRBucketSyncLedgerStore.load(userId: userID, defaults: defaults)
            let marked = days.filter(ledger.deletionDays.contains)
            guard let deletions, !marked.isEmpty else { return true }
            guard let emptied = await emptiedWindows(
                marked,
                rows: rows,
                sent: sentHere.pulseWindows(of: marked, ownerID: userID),
                deletionsReported: ledger.deletionsReported,
                between: cutover,
                and: end
            ) else { return false }
            let ids = emptied.keys.sorted().flatMap { emptied[$0] ?? [] }.map {
                HealthKitHRBucketRow(bucketStartUTC: $0, averageBpm: 0, minBpm: 0, maxBpm: 0).externalId
            }
            for start in stride(from: 0, to: ids.count, by: OutboxQueue.maxHealthKitDeletionIDs) {
                guard isCurrent(id), keychain.getString(forKey: KeychainKey.userID) == userID else { return false }
                do {
                    try await deletions.reconcileEmptiedStats(
                        Array(ids[start ..< min(start + OutboxQueue.maxHealthKitDeletionIDs, ids.count)]),
                        computedAt: now
                    )
                } catch where HealthSampleDeletionForwarder.isRefusedForGood(error) {
                    HLLog.healthKit.error("HR-BUCKET windows without pulse: the server refused the removal")
                } catch {
                    return false
                }
            }
            guard isCurrent(id) else { return false }
            for (day, starts) in emptied {
                sentHere.removePulse(starts, day: day, ownerID: userID, now: now)
            }
            HRBucketSyncLedgerStore.update(userId: userID, defaults: defaults, now: now) { current in
                for (day, starts) in emptied {
                    for start in starts {
                        // The same pulse can come back; it is new then.
                        current.accepted[day]?[HRBucketSyncLedger.slot(of: start)] = nil
                    }
                }
                // A deletion reported meanwhile keeps its marks.
                if current.deletionsSeenAt == ledger.deletionsSeenAt {
                    current.deletionDays.subtract(marked)
                    current.deletionsReported = 0
                }
            }
            return true
        }
    }

    extension HealthKitHRBucketSyncCoordinator: HealthKitHRBucketSyncing {
        public func triggerHRBucketSync(lookbackHours: Int) async {
            _ = await sync(lookbackHours: lookbackHours)
        }

        public func triggerHRBucketSync(lookbackHours: Int, isExpired: @escaping @Sendable () -> Bool) async {
            _ = await sync(lookbackHours: lookbackHours, isExpired: isExpired)
        }

        public nonisolated func requestHRBucketSweep() {
            Task { await self.sync() }
        }

        /// Waits for the sweep in flight and the reruns it owes, never past
        /// its deadline, and not at all for a sweep already past it.
        public func awaitHRBucketSweep() async {
            while let run = running, !isStale(run), !Task.isCancelled {
                guard case .finished = await BoundedWait.value(of: run.task, limit: remainingWait(for: run)) else {
                    return
                }
            }
        }
    }

#endif
