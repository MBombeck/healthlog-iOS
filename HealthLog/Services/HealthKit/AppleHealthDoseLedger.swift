import Foundation

// The Apple-medication dose ledger.
//
// The shipped importer kept one `Date` watermark: it imported whatever it could,
// then moved the watermark to the newest instant it managed to import. Two
// events are permanently lost that way, and Wave 0 pinned both:
//
//   * A dose whose concept is not mirrored yet is *held back* on purpose. If any
//     later dose lands in the same sweep, the watermark jumps past the held one
//     and the next read — which starts at the watermark — never offers it again.
//   * Two doses can share an instant. `event.recordedAt > cursor` drops the
//     sibling that shares the watermark's own instant, so an equal-timestamp
//     pair loses one row even when both were importable.
//
// A timestamp cannot express "everything up to here landed EXCEPT these three".
// This ledger can: it stores a horizon plus the explicit set of dose identities
// that are known and not yet terminally accounted for, and the next read resumes
// at the *oldest pending* instant rather than the newest imported one.
//
// Three properties are deliberate:
//
//   * Identity is the HealthKit dose-event UUID — the same value the bulk route
//     already carries as `externalId`, so the ledger, the wire payload, and the
//     server's dedup key are one identity rather than three.
//   * The partition is `{owner, appleMedication, HKMedicationDoseEvent}`, built
//     from the admitted owner lease. A blank owner cannot construct a key, so
//     this ledger can never become installation-global the way the date cursor
//     was per-user-but-not-per-session.
//   * A write counts only after a read-back returns the same record. A silently
//     lost `UserDefaults` write can therefore never leave the importer claiming
//     doses are accounted for when they are not — the same rule
//     `DurableHealthCursorStore` applies to sample anchors.
//
// The legacy `hl.medications.appleHealth.doseCursor.<token>` value is read once,
// to seed the horizon, and then never written again. It is not deleted: it is
// the rollback material for this plan, frozen at whatever the last watermark
// sweep left behind.

/// Durable, owner-partitioned per-dose progression for the Apple Health
/// medication importer.
struct AppleHealthDoseLedger: Sendable {
    /// On-disk format version. Bumping it makes every older record read as
    /// absent rather than as silently-compatible.
    static let formatVersion = 2

    /// The HealthKit object type this ledger tracks. Part of the partition key
    /// so the medication source can never collide with another importer's.
    static let typeIdentifier = "HKMedicationDoseEvent"

    /// One partition's progression.
    ///
    /// `horizon` is the newest instant this importer has *observed*; `pending`
    /// is every observed dose that is not yet terminally accounted for, with the
    /// instant it was recorded at. The pair is what makes a hole expressible:
    /// the horizon may move forward while a hole behind it stays open.
    struct Record: Codable, Sendable, Equatable {
        let version: Int
        let horizon: Date?
        let pending: [String: Date]
        /// `true` once the legacy date watermark has been folded in, so the
        /// seed happens exactly once even if the legacy value is later cleared.
        let seededFromDateCursor: Bool
        let updatedAt: Date
        /// Doses already accounted for inside the trailing window, so the
        /// re-read of that window never sends them again. `nil` in a record
        /// written before the window existed.
        var settled: [String: Date]?
        /// The medication concepts the last sweep read. A concept missing here
        /// was just shared with HealthLog, and its doses are read in full once.
        /// `nil` until the first sweep that could read the medication list.
        var knownConcepts: [String]?
    }

    /// How far behind the horizon every sweep reads again. A dose logged
    /// late with an earlier time (entered afterwards, edited, synced late from
    /// the Watch) lands behind the horizon, and only a re-read finds it.
    static let trailingWindow: TimeInterval = 7 * 24 * 60 * 60

    private let storage: HealthSyncCursorStorage
    private let key: HealthSyncCursorKey
    private let clock: @Sendable () -> Date
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        storage: HealthSyncCursorStorage,
        key: HealthSyncCursorKey,
        clock: @escaping @Sendable () -> Date = Date.init
    ) {
        self.storage = storage
        self.key = key
        self.clock = clock
    }

    /// The partition this ledger writes, derived from the admitted owner lease
    /// rather than from an ambient user id.
    static func key(for owner: HealthSyncOwnerLease) -> HealthSyncCursorKey? {
        owner.cursorKey(typeIdentifier: typeIdentifier)
    }

    /// Storage key. A distinct suffix in the Phase-07 cursor namespace so a
    /// diagnostics dump shows the ledger next to the anchors it replaces, and so
    /// it can never be mistaken for an `HKQueryAnchor` blob.
    var storageKey: String {
        key.storageKey + ".doseLedger"
    }

    // MARK: - Reads

    /// The stored record, or `nil` when the partition has never been written or
    /// carries a version this build does not understand. Both read as "no
    /// progress", which costs a re-read rather than a lost dose.
    func record() -> Record? {
        guard let data = storage.read(storageKey),
              let decoded = try? decoder.decode(Record.self, from: data),
              decoded.version == Self.formatVersion else
        {
            return nil
        }
        return decoded
    }

    /// The instant the next HealthKit read must start from.
    ///
    /// The oldest still-pending dose when there is one, otherwise the horizon.
    /// `HKQuery.predicateForSamples(withStart:end:)` includes its start instant,
    /// so resuming *at* the pending instant re-offers that dose **and** every
    /// equal-timestamp sibling — which is exactly the second defect the
    /// watermark had.
    ///
    /// `nil` means "no bound": either a genuine first sweep, or a partition
    /// whose record could not be read.
    func resumeInstant() -> Date? {
        guard let record = record() else { return nil }
        if let oldestPending = record.pending.values.min() { return oldestPending }
        return record.horizon
    }

    /// Where the HealthKit read starts: the trailing window behind the
    /// horizon, or the oldest pending dose when that is earlier. `nil` reads
    /// everything, like ``resumeInstant()``.
    func readStart() -> Date? {
        guard let record = record() else { return nil }
        let trailing = record.horizon?.addingTimeInterval(-Self.trailingWindow)
        return [record.pending.values.min(), trailing].compactMap { $0 }.min()
    }

    /// Doses inside the trailing window that are already accounted for.
    func settledIdentities() -> Set<String> {
        guard let settled = record()?.settled else { return [] }
        return Set(settled.keys)
    }

    /// The medication concepts seen so far; `nil` when never recorded.
    func knownConcepts() -> Set<String>? {
        record()?.knownConcepts.map(Set.init)
    }

    /// Dose identities this ledger is still waiting to account for. Operator-
    /// grade: the count is what a diagnostics surface reports.
    func pendingIdentities() -> Set<String> {
        guard let record = record() else { return [] }
        return Set(record.pending.keys)
    }

    // MARK: - Writes

    /// Folds the legacy date watermark into a fresh partition exactly once.
    ///
    /// The legacy value is *read*, never moved and never deleted: it stays where
    /// the pre-Phase-07 importer wrote it, which is what makes a rollback of this
    /// plan resume from the same place it stopped. A partition that already has
    /// a record is left alone, so the seed cannot re-run and rewind a horizon.
    ///
    /// - Returns: `true` when this call created the record.
    @discardableResult
    func seedFromDateCursorIfNeeded(
        _ legacyWatermark: Date?,
        requiring lease: HealthSyncAuthenticatedLease
    ) throws -> Bool {
        guard record() == nil else { return false }
        try write(
            Record(
                version: Self.formatVersion,
                horizon: legacyWatermark,
                pending: [:],
                seededFromDateCursor: true,
                updatedAt: clock()
            ),
            requiring: lease
        )
        return true
    }

    /// Records what one sweep observed and what it terminally accounted for.
    ///
    /// - Parameters:
    ///   - observed: every dose this sweep read, with its recorded instant.
    ///   - accountedFor: the identities that are terminally done — landed on the
    ///     server, deterministically refused by it, or not importable by
    ///     contract. Everything else stays pending, including doses held back
    ///     because their concept is not mirrored yet and doses in a chunk that
    ///     never reached the server.
    ///   - readWindow: **1.4 / iOS 27** — how far back the sweep could read
    ///     dose events. A pending dose older than that cannot come back, so its
    ///     absence says nothing and it stays pending.
    ///   - knownConcepts: the medication concepts this sweep read; `nil` when
    ///     the list could not be read, which keeps the stored set.
    ///
    /// The horizon only ever moves forward, and it moving forward is safe
    /// precisely because the holes travel with it in `pending`.
    func commit(
        observed: [String: Date],
        accountedFor: Set<String>,
        readWindow: HealthReadWindow = .unlimited,
        knownConcepts: Set<String>? = nil,
        requiring lease: HealthSyncAuthenticatedLease
    ) throws {
        let previous = record()
        // Everything within the read window is re-observed, so a previously
        // pending identity that does not come back was deleted in Apple Health
        // and is correctly dropped rather than held forever. One that lies
        // before a limited window (iOS 27) could not come back and is kept: a
        // dose that never reached the server must not be dropped as deleted.
        let unreadable = (previous?.pending ?? [:]).filter { identity, instant in
            observed[identity] == nil && readWindow.hidesAbsence(endingAt: instant)
        }
        let pending = observed.filter { !accountedFor.contains($0.key) }.merging(unreadable) { current, _ in current }
        let horizon = [previous?.horizon, observed.values.max()]
            .compactMap { $0 }
            .max()
        // Settled doses are kept as long as a read can see them again: the
        // trailing window, or back to the oldest pending dose, where the read
        // starts while one is open. Otherwise a held dose would make every
        // sweep post the settled ones behind it again.
        let trailing = horizon?.addingTimeInterval(-Self.trailingWindow) ?? .distantPast
        let floor = min(trailing, pending.values.min() ?? trailing)
        let settled = (previous?.settled ?? [:])
            .merging(observed.filter { accountedFor.contains($0.key) }) { _, new in new }
            .filter { $0.value >= floor && pending[$0.key] == nil }
        // The list as it is now: a medication taken away and shared again
        // counts as new once more. An unreadable list keeps the stored one.
        let concepts = knownConcepts.map { $0.sorted() } ?? previous?.knownConcepts
        try write(
            Record(
                version: Self.formatVersion,
                horizon: horizon,
                pending: pending,
                seededFromDateCursor: previous?.seededFromDateCursor ?? true,
                updatedAt: clock(),
                settled: settled,
                knownConcepts: concepts
            ),
            requiring: lease
        )
    }

    /// After a data reset: no dose is at the server, so the next read starts at
    /// the beginning. The old date watermark is not folded in again.
    func startOver(requiring lease: HealthSyncAuthenticatedLease) throws {
        try write(
            Record(version: Self.formatVersion, horizon: nil, pending: [:], seededFromDateCursor: true, updatedAt: clock()),
            requiring: lease
        )
    }

    /// Takes deleted doses out of the pending set. The settled set keeps
    /// them: it only stops a re-read from sending a dose twice.
    func forget(_ identities: Set<String>, requiring lease: HealthSyncAuthenticatedLease) throws {
        guard !identities.isEmpty, let current = record() else { return }
        let pending = current.pending.filter { !identities.contains($0.key) }
        guard pending.count != current.pending.count else { return }
        try write(
            Record(
                version: Self.formatVersion,
                horizon: current.horizon,
                pending: pending,
                seededFromDateCursor: current.seededFromDateCursor,
                updatedAt: clock(),
                settled: current.settled,
                knownConcepts: current.knownConcepts
            ),
            requiring: lease
        )
    }

    // MARK: - Private

    /// Validate, write, read back, validate again — the same ordering
    /// `DurableHealthCursorStore.save` uses, and for the same reason: an account
    /// replacement that lands during the write must not leave the new owner's
    /// partition carrying the old owner's progression.
    private func write(_ record: Record, requiring lease: HealthSyncAuthenticatedLease) throws {
        try lease.requireCurrent()
        guard lease.ownerID == key.ownerID else {
            throw HealthSyncCursorStoreError.partitionOwnerMismatch
        }
        guard let encoded = try? encoder.encode(record) else {
            throw HealthSyncCursorStoreError.malformedAnchor
        }
        storage.write(storageKey, encoded)
        guard let readBack = self.record(), readBack == record else {
            throw HealthSyncCursorStoreError.writeNotVerified
        }
        try lease.requireCurrent()
    }
}
