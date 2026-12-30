import Foundation
import Synchronization

/// Why the heart-rate bucket path did — or did not — upload, named after the
/// gate that decided it.
///
/// The raw values are the words a tester reads in Sync Diagnostics and greps
/// for in Console (`HR-BUCKET … gate=<rawValue>`). They are fixed enum cases,
/// never data, so they are safe to log `.public`.
enum HRBucketGate: String, Codable, Sendable, CaseIterable {
    /// The sweep posted buckets and the server accepted every one of them.
    case uploaded
    /// The sweep ran and every bucket it found was already accepted.
    case upToDate
    /// No bearer token in the Keychain (signed out).
    case noAuthToken
    /// The bucket regime starts at the next UTC midnight; nothing is due yet.
    case cutoverPending
    /// HealthKit refused the statistics query because the device is locked.
    case healthDataLocked
    /// The statistics query failed for another reason.
    case queryFailed
    /// The upload hit a transient condition (offline, throttled, 5xx). The
    /// next sweep retries; the raw path keeps handing heart rate over.
    case uploadDeferred
    /// The server did not accept the buckets (a non-terminal skip, a 4xx, an
    /// undecodable answer). The raw path falls back for days without buckets.
    case uploadFailed
    /// Raw fallback: the last sweep failed, so a heart-rate sample on a day
    /// without accepted buckets went up per sample instead of being dropped.
    case rawFallbackSweepFailed
    /// Raw fallback: heart rate was handed to the bucket path more than
    /// ``HRBucketSyncLedger/starvationLimit`` ago and no sweep has run since.
    case rawFallbackSweepStarved

    /// `true` for the outcomes that prove the bucket path works end to end.
    var isSuccess: Bool {
        self == .uploaded || self == .upToDate || self == .cutoverPending
    }

    /// Reads a stored ledger event. Offline-mode builds recorded `standalone`,
    /// which meant a device without a server account. Any other unknown gate
    /// throws, and ``HRBucketSyncLedger/init(from:)`` drops that one event.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        if raw == "standalone" {
            self = .noAuthToken
            return
        }
        guard let gate = HRBucketGate(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown heart-rate bucket gate \(raw)"
            )
        }
        self = gate
    }
}

/// Per-account, device-local record of what the heart-rate bucket path has
/// proven to the server, one UTC day at a time.
///
/// **Why a ledger and not a cursor.** Until 1.1.0 (289) the sweep kept one
/// cursor — the newest uploaded bucket — and re-read HealthKit from just before
/// it. Two things fell through that shape. A sample HealthKit receives after
/// the sweep (a Withings or Watch sync hours later) lands before the cursor and
/// was never read again. And a sweep that never ran left no trace at all, while
/// the per-sample path had already dropped the day's heart rate: a day with
/// neither raw rows nor buckets.
///
/// The ledger answers per UTC day instead:
/// - ``bucketDays`` — at least one bucket of the day was accepted. The day
///   belongs to the bucket shape; the per-sample path never falls back on it.
/// - ``rawDays`` — the per-sample path fell back for the day. The sweep never
///   buckets it, so the server never sees both shapes on one day.
/// - ``settledDays`` — a closed day that a successful sweep read in full. It is
///   not read again unless the per-sample path saw a late sample for it
///   (``dirtyDays``).
/// - ``accepted`` — for the open days (today and yesterday, UTC), the
///   fingerprint of every bucket the server accepted, so a sweep posts only
///   new or changed buckets.
///
/// **Partition** mirrors ``HRBucketCutoverStore``: one JSON value in
/// `UserDefaults` under `hl.healthkit.hrBucketLedger.<userId-token>`. Like the
/// bucket cursor it survives a logout, because it describes what this
/// account's server rows already are; another account reads its own key.
struct HRBucketSyncLedger: Codable, Equatable, Sendable {
    /// How long heart rate may wait for a sweep before the per-sample path
    /// stops trusting the bucket path for days that have no buckets yet.
    static let starvationLimit: TimeInterval = 3600

    /// How far back a sweep reaches for a day that never got buckets.
    static let sweepReach = 90

    /// Days kept in the sets; older entries are pruned on every write.
    static let retainedDays = 120

    /// How long a sweep's claim on a day holds at most: well past the
    /// longest a sweep may run before the next request abandons it.
    static let reservationLifetime: TimeInterval = 600

    /// Whether a sweep is uploading `day` right now.
    func isReserved(_ day: Int, now: Date) -> Bool {
        guard let claimed = reservedDays[day] else { return false }
        return now.timeIntervalSince(claimed) < Self.reservationLifetime
    }

    var bucketDays: Set<Int> = []
    var rawDays: Set<Int> = []
    var settledDays: Set<Int> = []
    var dirtyDays: Set<Int> = []
    /// #20 (bughunt 12/2026) — days a sweep is uploading right now, with the
    /// moment it claimed each (``HRBucketSyncLedgerStore/reserve(day:userId:defaults:now:)``).
    /// While a claim stands the per-sample path treats the day as the
    /// buckets' own. A claim older than ``reservationLifetime`` (a sweep the
    /// process did not live to finish) counts for nothing.
    var reservedDays: [Int: Date] = [:]
    /// Open day → bucket start (whole seconds since the reference date) →
    /// fingerprint of the accepted values.
    var accepted: [Int: [Int: String]] = [:]

    /// Days this device sent windows for and that may hold one a deletion in
    /// Apple Health emptied. Only a reported deletion marks a day: an empty read
    /// alone looks the same without permission.
    var deletionDays: Set<Int> = []
    /// When the last of those deletions was reported.
    var deletionsSeenAt: Date?
    /// How many deleted samples were reported for ``deletionDays``. They cannot
    /// have emptied more windows than that.
    var deletionsReported = 0
    /// The day the person deleted all data. Days further back than a sweep
    /// reaches from there go up per sample again.
    var dataResetDay: Int?

    /// Start of the newest bucket the server accepted.
    var lastAcceptedBucket: Date?
    /// When a sweep last completed without a failure.
    var lastSuccessAt: Date?
    /// When a sweep last ended in ``HRBucketGate/queryFailed`` or
    /// ``HRBucketGate/uploadFailed``.
    var lastFailureAt: Date?
    /// Set when the per-sample path drops heart rate and no sweep is owed yet;
    /// cleared by the next successful sweep that started after it.
    var owedSince: Date?

    /// The latest outcome of either path.
    var lastEvent: Event?
    /// The latest outcome that was not an upload — the gate that suppressed
    /// the sweep or the raw fallback that replaced it.
    var lastSuppression: Event?

    struct Event: Codable, Equatable, Sendable {
        var gate: HRBucketGate
        var at: Date
        var count: Int
    }

    /// Whether the per-sample path may hand heart rate to the bucket sweep.
    ///
    /// `false` when the last sweep failed (and nothing succeeded since), or
    /// when heart rate has been waiting for a sweep longer than
    /// ``starvationLimit``. Never `false` for lack of history: a fresh ledger
    /// trusts the path, and the first hand-off kicks the first sweep.
    func isBucketPathHealthy(now: Date) -> Bool {
        unhealthyReason(now: now) == nil
    }

    /// The raw-fallback gate that applies right now, or `nil` while the path
    /// is healthy.
    func unhealthyReason(now: Date) -> HRBucketGate? {
        if let failure = lastFailureAt, lastSuccessAt.map({ $0 < failure }) ?? true {
            return .rawFallbackSweepFailed
        }
        if let owedSince, now.timeIntervalSince(owedSince) > Self.starvationLimit {
            return .rawFallbackSweepStarved
        }
        return nil
    }

    mutating func record(_ gate: HRBucketGate, at date: Date, count: Int = 0) {
        let event = Event(gate: gate, at: date, count: count)
        lastEvent = event
        if gate != .uploaded {
            lastSuppression = event
        }
    }

    /// After a data reset the server has neither buckets nor samples.
    mutating func startOver(today: Int) {
        bucketDays = []
        rawDays = []
        settledDays = []
        dirtyDays = []
        accepted = [:]
        deletionDays = []
        deletionsReported = 0
        dataResetDay = today
    }

    mutating func prune(today: Int) {
        let floor = today - Self.retainedDays
        bucketDays = bucketDays.filter { $0 >= floor }
        rawDays = rawDays.filter { $0 >= floor }
        settledDays = settledDays.filter { $0 >= floor }
        dirtyDays = dirtyDays.filter { $0 >= floor }
        reservedDays = reservedDays.filter { $0.key >= floor }
        accepted = accepted.filter { $0.key >= floor }
        deletionDays = deletionDays.filter { $0 >= floor }
    }

    // MARK: - UTC day arithmetic

    /// The reference date (2001-01-01T00:00:00Z) is itself a UTC midnight, so
    /// whole-day division of `timeIntervalSinceReferenceDate` is the UTC day.
    static func day(of date: Date) -> Int {
        Int((date.timeIntervalSinceReferenceDate / 86400).rounded(.down))
    }

    static func start(ofDay day: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(day) * 86400)
    }

    static func slot(of bucketStart: Date) -> Int {
        Int(bucketStart.timeIntervalSinceReferenceDate.rounded(.down))
    }

    /// The accepted values of one bucket, at a precision the server stores.
    static func fingerprint(_ row: HealthKitHRBucketRow) -> String {
        String(format: "%.3f|%.3f|%.3f", row.averageBpm, row.minBpm, row.maxBpm)
    }
}

extension HRBucketSyncLedger {
    /// Reads a stored ledger field by field. An event whose gate this build no
    /// longer knows is dropped on its own, so a removed gate never costs the
    /// recorded bucket, raw and settled days.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bucketDays = try container.decodeIfPresent(Set<Int>.self, forKey: .bucketDays) ?? []
        rawDays = try container.decodeIfPresent(Set<Int>.self, forKey: .rawDays) ?? []
        settledDays = try container.decodeIfPresent(Set<Int>.self, forKey: .settledDays) ?? []
        dirtyDays = try container.decodeIfPresent(Set<Int>.self, forKey: .dirtyDays) ?? []
        reservedDays = try container.decodeIfPresent([Int: Date].self, forKey: .reservedDays) ?? [:]
        accepted = try container.decodeIfPresent([Int: [Int: String]].self, forKey: .accepted) ?? [:]
        deletionDays = try container.decodeIfPresent(Set<Int>.self, forKey: .deletionDays) ?? []
        deletionsSeenAt = try container.decodeIfPresent(Date.self, forKey: .deletionsSeenAt)
        deletionsReported = try container.decodeIfPresent(Int.self, forKey: .deletionsReported) ?? 0
        dataResetDay = try container.decodeIfPresent(Int.self, forKey: .dataResetDay)
        lastAcceptedBucket = try container.decodeIfPresent(Date.self, forKey: .lastAcceptedBucket)
        lastSuccessAt = try container.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        lastFailureAt = try container.decodeIfPresent(Date.self, forKey: .lastFailureAt)
        owedSince = try container.decodeIfPresent(Date.self, forKey: .owedSince)
        lastEvent = try? container.decodeIfPresent(Event.self, forKey: .lastEvent)
        lastSuppression = try? container.decodeIfPresent(Event.self, forKey: .lastSuppression)
    }
}

/// The 144 ten-minute windows of one UTC day, one bit each.
struct HRBucketWindowSet: Equatable, Sendable {
    static let windowsPerDay = 144

    private(set) var bits: [UInt64] = [0, 0, 0]

    init(bits: [UInt64] = []) {
        if bits.count == self.bits.count { self.bits = bits }
    }

    static func index(of start: Date) -> Int {
        let slot = HRBucketSyncLedger.slot(of: start)
        return ((slot % 86400 + 86400) % 86400) / 600
    }

    mutating func insert(_ start: Date) {
        let index = Self.index(of: start)
        bits[index / 64] |= 1 << UInt64(index % 64)
    }

    mutating func remove(_ start: Date) {
        let index = Self.index(of: start)
        bits[index / 64] &= ~(1 << UInt64(index % 64))
    }

    func contains(_ start: Date) -> Bool {
        let index = Self.index(of: start)
        return bits[index / 64] & (1 << UInt64(index % 64)) != 0
    }
}

/// Load / mutate / clear for ``HRBucketSyncLedger``.
///
/// Every mutation is one read-modify-write under a process-wide lock: the
/// per-sample gate (on the `HealthLogStandard` actor) and the sweep (on the
/// coordinator actor) both write, and a sweep that saved a ledger it loaded
/// before an upload would erase a raw fallback recorded in the meantime.
enum HRBucketSyncLedgerStore {
    static let defaultsKeyPrefix = "hl.healthkit.hrBucketLedger."

    private static let lock = Mutex(())

    static func key(for userId: String?) -> String {
        defaultsKeyPrefix + HealthKitBackfillWindowStore.partitionToken(for: userId)
    }

    static func load(userId: String?, defaults: UserDefaults = .standard) -> HRBucketSyncLedger {
        lock.withLock { _ in read(userId: userId, defaults: defaults) }
    }

    /// Applies `mutate` atomically and persists the result when it changed.
    @discardableResult
    static func update<Result>(
        userId: String?,
        defaults: UserDefaults = .standard,
        now: Date = Date(),
        _ mutate: (inout HRBucketSyncLedger) -> Result
    ) -> Result {
        lock.withLock { _ in
            var ledger = read(userId: userId, defaults: defaults)
            let before = ledger
            let result = mutate(&ledger)
            ledger.prune(today: HRBucketSyncLedger.day(of: now))
            if ledger != before, let data = try? JSONEncoder().encode(ledger) {
                defaults.set(data, forKey: key(for: userId))
            }
            return result
        }
    }

    /// #20 (bughunt 12/2026) — claims `day` for a bucket upload, unless the
    /// per-sample path has already made it a raw day. While the claim stands
    /// ``HRBucketRawGate`` counts the day as the buckets' own and never falls
    /// back to raw on it: checking again after the upload would be too late,
    /// the buckets would already be on the server. Every `true` is paired
    /// with one ``release(day:userId:defaults:now:)``.
    static func reserve(day: Int, userId: String?, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        update(userId: userId, defaults: defaults, now: now) { ledger -> Bool in
            guard !ledger.rawDays.contains(day) else { return false }
            ledger.reservedDays[day] = now
            return true
        }
    }

    /// The ledger under `key` came from another phone: what was deleted or came
    /// late there is not owed here. The rest says what shape each day has at the server,
    /// which is the same on every phone.
    static func forgetOpenWork(key: String, defaults: UserDefaults) {
        lock.withLock { _ in
            guard let data = defaults.data(forKey: key),
                  var ledger = try? JSONDecoder().decode(HRBucketSyncLedger.self, from: data) else { return }
            ledger.dirtyDays = []
            ledger.deletionDays = []
            ledger.deletionsReported = 0
            ledger.deletionsSeenAt = nil
            guard let reset = try? JSONEncoder().encode(ledger) else { return }
            defaults.set(reset, forKey: key)
        }
    }

    /// Ends the claim of ``reserve(day:userId:defaults:now:)``.
    static func release(day: Int, userId: String?, defaults: UserDefaults = .standard, now: Date = Date()) {
        update(userId: userId, defaults: defaults, now: now) { ledger in
            ledger.reservedDays[day] = nil
        }
    }

    private static func read(userId: String?, defaults: UserDefaults) -> HRBucketSyncLedger {
        guard let data = defaults.data(forKey: key(for: userId)),
              let ledger = try? JSONDecoder().decode(HRBucketSyncLedger.self, from: data) else
        {
            return HRBucketSyncLedger()
        }
        return ledger
    }
}

/// The per-sample half of the hand-off: may this heart-rate sample be dropped
/// because the bucket sweep owns its day?
///
/// Until 1.1.0 (289) the answer was "yes, whenever the day uploads as buckets",
/// whether or not a bucket ever reached the server. Now a sample is dropped
/// only while the bucket path is healthy, or when its day already carries
/// accepted buckets. Otherwise it goes up per sample and its day is recorded
/// as raw, so the sweep leaves that day alone and the server never holds both
/// shapes for it.
enum HRBucketRawGate {
    /// `true` ⇒ drop the sample from the per-sample batch.
    static func shouldDrop(
        sampleDate: Date,
        userId: String?,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard HRUploadModeSchedule.mode(at: sampleDate, userId: userId, now: now, defaults: defaults) == .buckets else {
            return false
        }
        let day = HRBucketSyncLedger.day(of: sampleDate)
        var fallback: HRBucketGate?
        let drop = HRBucketSyncLedgerStore.update(userId: userId, defaults: defaults, now: now) { ledger -> Bool in
            if ledger.rawDays.contains(day) { return false }
            // No sweep after the data reset reaches this day.
            if let reset = ledger.dataResetDay, day < reset - HRBucketSyncLedger.sweepReach { return false }
            // #20 — a day a sweep is uploading belongs to the buckets already.
            let ownedByBuckets = ledger.bucketDays.contains(day) || ledger.settledDays.contains(day)
                || ledger.isReserved(day, now: now)
            if !ownedByBuckets, let gate = ledger.unhealthyReason(now: now) {
                // Recorded and logged once per day, not once per sample.
                ledger.rawDays.insert(day)
                ledger.dirtyDays.remove(day)
                ledger.accepted[day] = nil
                ledger.record(gate, at: now)
                fallback = gate
                return false
            }
            // A late sample for a day the sweep already closed: read it again.
            if ledger.settledDays.contains(day) {
                ledger.dirtyDays.insert(day)
            }
            if ledger.owedSince == nil {
                ledger.owedSince = now
            }
            return true
        }
        if let fallback {
            // The gate name is a fixed enum case and the day an index — no
            // sample, value or account. `.public` is correct here.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.notice("HR-BUCKET raw fallback — gate=\(fallback.rawValue, privacy: .public)")
        }
        return drop
    }
}
