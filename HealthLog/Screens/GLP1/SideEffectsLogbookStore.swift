import Foundation
import Observation

/// Backing store for the side-effects logbook section.
///
/// **Server round-trip.** The local `GLP1LocalRepository` is the
/// optimistic on-device cache (instant render, offline-safe). When a server
/// pairing exists (`serverRepo != nil`), every create/delete is *also* mirrored
/// to `…/medications/[id]/side-effects` through the Outbox + idempotency-key
/// pipeline (`MedicationTherapyLogRepository`): the server write is attempted,
/// and on a retriable failure it lands in the Outbox and replays on
/// reachability + foreground. On 2xx the Outbox entry clears. The server row id
/// is back-written onto the local row so subsequent deletes target the right
/// server log. Without a server repo (`serverRepo == nil`) it stays purely
/// local: nothing is enqueued, nothing replays. Default query window is 90 days.
@MainActor
@Observable
public final class SideEffectsLogbookStore {
    public let medicationID: String
    public private(set) var entries: [SideEffectEntrySnapshot] = []
    public private(set) var error: HLError?
    public private(set) var isLoading: Bool = false
    /// What the server offers to log for this medication (#302); the last
    /// known list while there is no connection.
    public private(set) var taxonomy: SideEffectTaxonomy?

    private let repo: GLP1LocalRepository
    /// Non-nil → mirror writes +
    /// hydrate reads from the server.
    private let serverRepo: MedicationTherapyLogRepository?
    private let windowDays: Int

    public init(
        medicationID: String,
        repo: GLP1LocalRepository,
        serverRepo: MedicationTherapyLogRepository? = nil,
        windowDays: Int = 90
    ) {
        self.medicationID = medicationID
        self.repo = repo
        self.serverRepo = serverRepo
        self.windowDays = windowDays
    }

    public func load() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            // SWR: paint the local cache first.
            entries = try await repo.sideEffects(
                medicationID: medicationID,
                sinceDays: windowDays
            )
            // Reconcile against the server (cache-first, then refresh).
            if let serverRepo {
                if taxonomy == nil { taxonomy = await serverRepo.rememberedTaxonomy(medicationID: medicationID) }
                let remote = try await serverRepo.sideEffectList(
                    medicationID: medicationID, sinceDays: windowDays
                )
                taxonomy = remote.taxonomy
                entries = await reconcile(local: entries, remote: remote.items)
            }
        } catch let err as HLError {
            error = err
        } catch {
            self.error = .unknown(String(describing: error))
        }
    }

    /// Logs a side effect. Answers `nil` once it is on the device and the
    /// failure otherwise, so the sheet can stay open with the entry. An entry
    /// the server refused as invalid is taken back off the device: left there
    /// it would never sync, and saving again would log it twice.
    @discardableResult
    public func log(
        loggedAt: Date,
        entry: String,
        severity: Int,
        note: String?
    ) async -> HLError? {
        let inserted: SideEffectEntrySnapshot
        do {
            // Local write first (instant + offline-safe).
            inserted = try await repo.addSideEffect(
                medicationID: medicationID,
                loggedAt: loggedAt,
                entry: entry,
                severity: severity,
                note: note
            )
        } catch {
            return PenInventoryStore.hlError(error)
        }
        // Mirror to the server (Outbox-on-failure inside the repo).
        if let serverRepo {
            let body = MedicationSideEffectCreate(
                entry: entry,
                severity: severity,
                occurredAt: loggedAt,
                notes: inserted.note
            )
            do {
                let created = try await serverRepo.createSideEffect(medicationID: medicationID, body: body)
                try? await repo.setSideEffectServerID(localID: inserted.id, serverID: created.id)
            } catch let err as HLError where err.shouldPersistToOutbox {
                // Queued for replay (incl. a transient-refresh 401 the
                // repo durably enqueued) — keep the local row, no banner.
            } catch where PenInventoryStore.isFinalRejection(error) {
                try? await repo.deleteSideEffect(id: inserted.id)
                return PenInventoryStore.hlError(error)
            } catch {
                // Not a refusal of the entry (an undecodable 2xx answer, a
                // server without the route): the entry stays, the banner says so.
                self.error = PenInventoryStore.hlError(error)
            }
        }
        entries = mergeSortedDescending(existing: entries, inserted: inserted)
        return nil
    }

    /// Deletes an entry. A failure lands in ``error`` for the screen's banner.
    @discardableResult
    public func delete(id: String) async -> Bool {
        error = nil
        do {
            // Resolve the server id before the local delete drops the mapping.
            let removed = entries.first { $0.id == id }
            let serverID = await serverID(ofEntry: id, loaded: removed)
            try await repo.deleteSideEffect(id: id)
            entries.removeAll { $0.id == id }
            if let serverRepo, let serverID {
                do {
                    try await serverRepo.deleteSideEffect(medicationID: medicationID, logID: serverID)
                } catch let err as HLError where err.shouldPersistToOutbox {
                    // Queued for replay (incl. a transient-refresh 401) — no banner.
                } catch HLError.server(status: 404, code: _, message: _) {
                    // Another device was first: what was asked for is done.
                } catch {
                    // The server still has it: gone from the list it would
                    // only come back with the next load.
                    if let removed { entries = mergeSortedDescending(existing: entries, inserted: removed) }
                    throw error
                }
            }
            return true
        } catch {
            self.error = PenInventoryStore.hlError(error)
            return false
        }
    }

    /// The server's id of an entry about to be deleted: the one kept with the
    /// device's row, else the loaded row's own (an entry from the web or
    /// another device is only in memory). An entry logged offline has neither:
    /// while it waits to be sent it is taken back, afterwards the server is
    /// asked for it.
    private func serverID(ofEntry id: String, loaded: SideEffectEntrySnapshot?) async -> String? {
        if let stored = try? await repo.sideEffectServerID(localID: id) { return stored }
        if let known = loaded?.serverID { return known }
        guard let serverRepo, let loaded, let entry = loaded.serverEntry else { return nil }
        let withdrawn = await serverRepo.withdrawSideEffect(
            medicationID: medicationID,
            entry: entry,
            severity: loaded.likertSeverity,
            occurredAt: loaded.loggedAt
        )
        if withdrawn { return nil }
        let known = Set(entries.compactMap(\.serverID))
        let remote = try? await serverRepo.sideEffects(medicationID: medicationID, sinceDays: windowDays)
        return remote?.first { !known.contains($0.id) && Self.isSame($0, as: loaded) }?.id
    }

    /// The server's copy of an entry this device logged: same symptom, same
    /// severity, same time (the wire keeps whole seconds).
    private static func isSame(_ row: MedicationSideEffectDTO, as entry: SideEffectEntrySnapshot) -> Bool {
        row.entry == entry.serverEntry && max(1, min(5, row.severity)) == entry.likertSeverity
            && abs(row.occurredAt.timeIntervalSince(entry.loggedAt)) < 1
    }

    /// Reconcile the local cache with the server truth. Server rows the local
    /// store hasn't mirrored yet (e.g. created on web/another device) are merged
    /// in; rows already mirrored (same server id) are deduped on the local copy.
    /// An entry logged offline learns its server id here, once the outbox has
    /// sent it; until then it stood beside its own copy.
    private func reconcile(
        local: [SideEffectEntrySnapshot],
        remote: [MedicationSideEffectDTO]
    ) async -> [SideEffectEntrySnapshot] {
        var knownServerIDs = Set(local.compactMap(\.serverID))
        var merged = local
        let waiting = local.indices.filter { local[$0].serverID == nil }
        let arrived = remote.filter { !knownServerIDs.contains($0.id) }
        for pair in OfflineEntryMatch.pairs(waiting, arrived, isSame: { Self.isSame($1, as: local[$0]) }) {
            let index = waiting[pair.local], row = arrived[pair.remote]
            knownServerIDs.insert(row.id)
            merged[index] = local[index].mirrored(as: row.id)
            try? await repo.setSideEffectServerID(localID: local[index].id, serverID: row.id)
        }
        for row in remote where !knownServerIDs.contains(row.id) {
            var entry = SideEffectEntrySnapshot(
                id: row.id,
                medicationID: medicationID,
                loggedAt: row.occurredAt,
                // As sent: an entry this build cannot map stays itself
                // and is shown under the server's name for it.
                kindRaw: row.entry,
                severity: max(1, min(5, row.severity)),
                note: row.notes,
                createdAt: row.createdAt ?? row.occurredAt,
                serverID: row.id,
                entryLabel: row.entryLabel
            )
            entry.noteUnreadable = row.notesUnreadable == true
            merged.append(entry)
        }
        merged.sort { $0.loggedAt > $1.loggedAt }
        return merged
    }

    // MARK: - Derived data

    /// The name of an entry: the server's, on the row or in its list, else the
    /// app's own word for it.
    func label(for entry: SideEffectEntrySnapshot) -> String {
        if let label = entry.entryLabel, !label.isEmpty { return label }
        if let kind = entry.kind { return SideEffectsLogbookSection.kindLabel(kind) }
        return taxonomy?.entry(entry.kindRaw)?.label
            ?? SideEffectsLogbookSection.kindLabel(.from(serverEntry: entry.kindRaw))
    }

    /// Per-kind aggregate row used by the summary chips.
    public struct SummaryRow: Sendable, Hashable, Identifiable {
        public let kind: SideEffectKind
        public let count: Int
        public let weight: Int
        public var id: SideEffectKind {
            kind
        }
    }

    /// Per-day group used by the logbook list.
    public struct DayGroup: Sendable, Hashable, Identifiable {
        public let day: Date
        public let rows: [SideEffectEntrySnapshot]
        public var id: Date {
            day
        }
    }

    /// Returns the per-kind aggregate over the loaded window. Used by the
    /// summary chips above the daily list to surface the dominant tone of
    /// recent intakes (e.g. "Übelkeit · 3× in 7 Tagen"). Severity-weighted:
    /// row severity is summed per kind so a single severe row outranks
    /// three mild ones. Result is sorted by descending weight; only kinds
    /// with at least one row appear.
    public var summaryByKind: [SummaryRow] {
        var counts: [SideEffectKind: (count: Int, weight: Int)] = [:]
        for entry in entries {
            // The chips name a dominant SYMPTOM and colour it by
            // weighted severity. The sentinel is not a symptom (two rows on it
            // may be two different taxonomy entries), and two rows on "other"
            // are two different things, so neither gets a chip; the rows
            // themselves stay in the day list below, labelled honestly.
            guard let kind = entry.kind, kind != .unknown, kind != .other else { continue }
            let prev = counts[kind] ?? (0, 0)
            counts[kind] = (prev.count + 1, prev.weight + entry.likertSeverity)
        }
        return counts
            .map { SummaryRow(kind: $0.key, count: $0.value.count, weight: $0.value.weight) }
            .sorted { $0.weight > $1.weight }
    }

    /// Entries bucketed by calendar day (newest-day-first). Used by the
    /// per-day list renderer so the section can group "today / yesterday
    /// / earlier" without per-row date headers.
    public var entriesByDay: [DayGroup] {
        let calendar = Calendar.current
        let buckets = Dictionary(grouping: entries) { entry in
            calendar.startOfDay(for: entry.loggedAt)
        }
        return buckets
            .map { DayGroup(day: $0.key, rows: $0.value.sorted { $0.loggedAt > $1.loggedAt }) }
            .sorted { $0.day > $1.day }
    }

    // MARK: - Internals

    private func mergeSortedDescending(
        existing: [SideEffectEntrySnapshot],
        inserted: SideEffectEntrySnapshot
    ) -> [SideEffectEntrySnapshot] {
        var merged = existing
        merged.append(inserted)
        merged.sort { $0.loggedAt > $1.loggedAt }
        return merged
    }
}
