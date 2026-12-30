import AppIntents
import Foundation
import Observation

/// `@MainActor @Observable` store backing the user-defined custom-metric
/// surfaces. Loads the metric catalog via ``CustomMetricsRepository``, holds the
/// per-metric value feed for whichever detail page is open, and drives
/// optimistic delete with a `HLUndoToast` for the DEFINITION only.
///
/// **NOT gated.** Unlike ``LabsStore`` there is no `isDisabled` flag: the server
/// routes carry no module gate and `custom-metrics` is absent from the module
/// registry (verified in the route files — see ``CustomMetricsRepository``).
/// Inventing a local gate would hide a surface the server happily serves.
///
/// **Two different delete semantics, deliberately surfaced differently.**
/// Deleting a METRIC is a server soft-delete whose values survive and which a
/// same-name re-create revives, so the optimistic removal + undo pill is honest
/// (the undo re-creates the definition, which the server resolves to a revive).
/// Deleting a VALUE is a HARD delete with no restore endpoint — so that path
/// gets a destructive confirmation and NO undo promise.
@MainActor
@Observable
public final class CustomMetricsStore {
    /// The metric catalog, name-ordered as the server returns it. Each row
    /// carries `latest` + `entryCount`.
    public private(set) var metrics: [CustomMetricDTO] = []
    /// Values for the metric whose detail page is open, keyed by metric id.
    /// Newest-first. Only the open metric is populated — the catalog read is the
    /// app-wide snapshot, this is per-page working state.
    public private(set) var entriesByMetric: [String: [CustomMetricEntryDTO]] = [:]
    /// Server-reported total per metric (drives the honest "N values" count and
    /// the load-more affordance, which the client-side array length cannot give
    /// once paging starts).
    public private(set) var entryTotalByMetric: [String: Int] = [:]

    public private(set) var isLoading = false
    public private(set) var isLoadingEntries = false
    public private(set) var lastError: String?
    /// True when the last error was the duplicate-name `409`. The editor reads
    /// this to show an inline `HLFormErrorText` instead of a generic banner.
    public private(set) var lastErrorWasDuplicateName = false

    /// The list was read in this process; until then it is empty, not known
    /// to be (#369).
    @ObservationIgnored public private(set) var hasLoaded = false
    /// Moves at a sign-out: an answer to the account that left is dropped.
    @ObservationIgnored private var accountGeneration = 0
    /// Fired after the list or a metric's values changed, for the widgets.
    /// Not at a sign-out: their snapshot is reset as a whole.
    @ObservationIgnored public var onMetricsDidChange: (@MainActor () -> Void)?

    private let repository: CustomMetricsRepository
    private let undo: UndoCoordinator?
    /// In-flight guard so overlapping `load()` calls coalesce.
    private var isReloading = false
    /// Calls that came while the list was being read.
    @ObservationIgnored private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    /// Page size for the value feed. Matches the server's own `limit` cap
    /// (`listCustomMetricEntriesSchema`: `1...500`) so one page backs the full
    /// chart + history for any realistic metric, and `loadMoreEntries` only
    /// engages for genuinely long histories.
    public static let entriesPageSize = CustomMetricsRepository.entriesPageCap

    public init(repository: CustomMetricsRepository, undo: UndoCoordinator? = nil) {
        self.repository = repository
        self.undo = undo
    }

    // MARK: - Reads

    /// Load the metric catalog. Overlapping calls coalesce, and each returns
    /// once the answer is there: a page opened by a link looks for its metric
    /// right after (#369).
    public func load() async {
        guard !isReloading else {
            await withCheckedContinuation { loadWaiters.append($0) }
            return
        }
        isReloading = true
        isLoading = true
        let generation = accountGeneration
        defer {
            // After a sign-out these belong to the next account's load.
            if generation == accountGeneration {
                isLoading = false
                isReloading = false
                resumeLoadWaiters()
            }
        }
        let heldBefore = entriesByMetric
        do {
            let answer = try await repository.customMetricsAnswer()
            guard generation == accountGeneration else { return }
            let namesChanged = answer.list.customMetrics.map(\.name) != metrics.map(\.name)
            metrics = answer.list.customMetrics
            if answer.isFresh { dropDeletedEntries(heldBefore) }
            // 1.5 SHORTCUT — the "Log <metric> in HealthLog" phrase names the
            // metrics; tell Siri when the list of names moved.
            if namesChanged { HealthLogAppShortcuts.updateAppShortcutParameters() }
            lastError = nil
            lastErrorWasDuplicateName = false
            hasLoaded = true
            onMetricsDidChange?()
        } catch {
            guard generation == accountGeneration else { return }
            applyError(error)
        }
    }

    /// Test-only: whether a second load waits for the first.
    var hasLoadWaiters: Bool {
        !loadWaiters.isEmpty
    }

    private func resumeLoadWaiters() {
        let waiting = loadWaiters
        loadWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// A value deleted on the web or on another device is still held here when
    /// its page was open before, and it is newer than the newest one the
    /// server names now. Only values `held` when the list was asked for are
    /// judged by it, and none that still wait for the server.
    private func dropDeletedEntries(_ held: [String: [CustomMetricEntryDTO]]) {
        for metric in metrics {
            guard let before = held[metric.id].map(Set.init), let current = entriesByMetric[metric.id] else { continue }
            let newest: Date
            if let latest = metric.latest {
                guard let at = APNsPayload.parseISO8601(latest.measuredAt) else { continue }
                newest = at
            } else {
                guard metric.entryCount == 0 else { continue }
                newest = .distantPast
            }
            let kept = current.filter { entry in
                guard before.contains(entry), !entry.isWaitingForServer,
                      let at = APNsPayload.parseISO8601(entry.measuredAt) else { return true }
                return at <= newest
            }
            guard kept.count < current.count else { continue }
            entriesByMetric[metric.id] = kept
            entryTotalByMetric[metric.id] = max(0, (entryTotalByMetric[metric.id] ?? current.count) - (current.count - kept.count))
        }
    }

    /// **#369 — a value was recorded past this store**, by Siri or a
    /// shortcut. The widgets and the Watch are fed from here and kept the old
    /// value until the app came to the front. A value the server's list does
    /// not have yet stands as one entered offline does in the app.
    public func entryWasRecorded(_ body: CustomMetricEntryCreate, id: String, metricID: String) async {
        await load()
        if !hasLoaded, let cached = await repository.cachedCustomMetrics() {
            // Offline in a process that had no list yet.
            metrics = cached.customMetrics
            hasLoaded = true
        }
        guard hasLoaded, let metric = metric(id: metricID), let at = APNsPayload.parseISO8601(body.measuredAt) else { return }
        if let known = metric.latest.flatMap({ APNsPayload.parseISO8601($0.measuredAt) }), known >= at { return }
        insertOptimisticEntry(from: body, id: id, metricID: metricID)
    }

    /// Load the first page of values for `metricID` (newest-first), replacing any
    /// previously held page for that metric.
    public func loadEntries(metricID: String) async {
        isLoadingEntries = true
        defer { isLoadingEntries = false }
        let generation = accountGeneration
        do {
            let response = try await repository.entries(
                metricID: metricID, limit: Self.entriesPageSize, offset: 0, sortDir: "desc"
            )
            guard generation == accountGeneration else { return }
            entriesByMetric[metricID] = response.entries
            entryTotalByMetric[metricID] = response.meta.total
            lastError = nil
            if hasLoaded { onMetricsDidChange?() }
        } catch {
            applyError(error)
        }
    }

    /// Append the next page of values for `metricID`. No-op once the loaded
    /// count has reached the server-reported total.
    public func loadMoreEntries(metricID: String) async {
        let loaded = entriesByMetric[metricID]?.count ?? 0
        let total = entryTotalByMetric[metricID] ?? 0
        guard loaded < total, !isLoadingEntries else { return }
        isLoadingEntries = true
        defer { isLoadingEntries = false }
        do {
            let response = try await repository.entries(
                metricID: metricID, limit: Self.entriesPageSize, offset: loaded, sortDir: "desc"
            )
            entriesByMetric[metricID, default: []].append(contentsOf: response.entries)
            entryTotalByMetric[metricID] = response.meta.total
            lastError = nil
        } catch {
            applyError(error)
        }
    }

    /// The live definition for `id`, re-read from the catalog so an edit
    /// repaints every page bound to it.
    public func metric(id: String) -> CustomMetricDTO? {
        metrics.first { $0.id == id }
    }

    /// Values held for `metricID`, newest-first (empty when the page has not
    /// loaded yet).
    public func entries(for metricID: String) -> [CustomMetricEntryDTO] {
        entriesByMetric[metricID] ?? []
    }

    /// True when more values exist server-side than are currently loaded.
    public func hasMoreEntries(for metricID: String) -> Bool {
        (entriesByMetric[metricID]?.count ?? 0) < (entryTotalByMetric[metricID] ?? 0)
    }

    // MARK: - Definition writes

    /// Define a new metric. Returns `true` on success (INCLUDING an offline
    /// queue — see below).
    @discardableResult
    public func createMetric(_ body: CustomMetricCreate) async -> Bool {
        lastError = nil
        lastErrorWasDuplicateName = false
        let provisionalID = OutboxQueue.makeProvisionalEntityID()
        do {
            _ = try await repository.createMetric(body, clientEntityId: provisionalID)
            await load()
            return true
        } catch let err as HLError where err.shouldPersistToOutbox {
            // Offline-create-is-SUCCESS doctrine (audit H-2, as `LabsStore`
            // applies it): the repository durably enqueued the create under a
            // stable idempotency key. Reporting a failure would invite a re-tap
            // that mints a SECOND key → two metrics on reconnect, and the
            // `(userId, name)` unique index would turn the second into a 409 the
            // user never triggered. Insert an optimistic row and return success.
            metrics.append(Self.optimisticMetric(from: body, id: provisionalID))
            metrics.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            lastError = nil
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Edit a metric definition, then reload.
    @discardableResult
    public func updateMetric(id: String, _ patch: CustomMetricPatch) async -> Bool {
        lastError = nil
        lastErrorWasDuplicateName = false
        do {
            switch try await WriteDelivery.of({ try await repository.updateMetric(id: id, patch) }) {
            case .sent:
                await load()
            case .queued:
                if let index = metrics.firstIndex(where: { $0.id == id }) { metrics[index] = metrics[index].applying(patch) }
            }
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Optimistically remove a metric + surface a `HLUndoToast`.
    ///
    /// The server delete is SOFT and its values are retained, so undo re-creates
    /// the definition under the same name — which the server resolves to a
    /// REVIVE of the tombstoned row, history and all (`route.ts:100-135`). That
    /// is why this path can honestly promise an undo despite there being no
    /// restore endpoint.
    ///
    /// `undoMessage` is already-localized copy resolved by the caller (the
    /// `HLUndoToast` adoption contract).
    public func deleteMetric(id: String, undoMessage: String) async {
        lastError = nil
        guard let index = metrics.firstIndex(where: { $0.id == id }) else { return }
        let removed = metrics.remove(at: index)
        defer { onMetricsDidChange?() }

        undo?.enqueue(message: undoMessage) { [weak self] in
            await self?.reviveMetric(removed)
        }

        do {
            try await repository.deleteMetric(id: id)
        } catch let err as HLError where err.shouldPersistToOutbox {
            // The delete is durably queued and WILL replay. Keep the optimistic
            // removal and the live undo affordance — rolling back here would make
            // the row reappear and vanish again after replay (a visible flicker).
            // Same doctrine as `LabsStore.deleteLab`. No error either: with the
            // last row gone the page would call its empty list a failed load.
            HLLog.ui.info("Custom-metric delete waits in the outbox: \(LogSanitizer.redact(String(describing: err)))")
        } catch {
            // Permanent failure — restore the row and drop the undo so the user
            // sees an honest state rather than a silently vanished metric.
            if !metrics.contains(where: { $0.id == id }) {
                metrics.insert(removed, at: min(index, metrics.count))
            }
            undo?.dismiss(reason: .cancelled)
            applyError(error)
        }
    }

    /// Undo leg of ``deleteMetric(id:undoMessage:)`` — re-POST the definition so
    /// the server revives the tombstoned row (and its values) under the same name.
    @discardableResult
    private func reviveMetric(_ metric: CustomMetricDTO) async -> Bool {
        await createMetric(CustomMetricCreate(
            name: metric.name,
            unit: metric.unit,
            targetLow: metric.targetLow,
            targetHigh: metric.targetHigh,
            decimals: metric.decimals,
            description: metric.description,
            // CU-35 (3) — an undo restores the metric AS IT WAS, consent
            // included. Dropping the flag here would quietly revoke a choice the
            // user never revisited; re-asserting it would be equally wrong if it
            // was off. Carry the removed row's own value.
            correlationEnabled: metric.correlationEnabled
        ))
    }

    // MARK: - Value writes

    /// Log a value against `metricID`, then refresh both the value feed and the
    /// catalog (the catalog row embeds `latest` + `entryCount`).
    @discardableResult
    public func createEntry(metricID: String, _ body: CustomMetricEntryCreate) async -> Bool {
        lastError = nil
        let provisionalID = OutboxQueue.makeProvisionalEntityID()
        do {
            _ = try await repository.createEntry(metricID: metricID, body, clientEntityId: provisionalID)
            await loadEntries(metricID: metricID)
            await load()
            return true
        } catch let err as HLError where err.shouldPersistToOutbox {
            // Offline-log-is-SUCCESS, same reasoning as `createMetric`. The
            // optimistic row carries the DEFINITION's current unit, which is what
            // the server will snapshot when the queued write replays.
            insertOptimisticEntry(from: body, id: provisionalID, metricID: metricID)
            lastError = nil
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Edit a logged value, then refresh the feed + catalog.
    @discardableResult
    public func updateEntry(
        metricID: String,
        entryID: String,
        _ patch: CustomMetricEntryPatch
    ) async -> Bool {
        lastError = nil
        do {
            switch try await WriteDelivery.of({ try await repository.updateEntry(metricID: metricID, entryID: entryID, patch) }) {
            case .sent:
                await loadEntries(metricID: metricID)
                await load()
            case .queued:
                if let index = entriesByMetric[metricID]?.firstIndex(where: { $0.id == entryID }) {
                    entriesByMetric[metricID]?[index] = entries(for: metricID)[index].applying(patch)
                    entriesByMetric[metricID]?.sort { $0.measuredAt > $1.measuredAt }
                }
            }
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Delete a logged value. **HARD delete — no undo is offered**, because the
    /// server has no restore endpoint for an entry (unlike lab results). The
    /// caller must confirm destructively before calling this.
    @discardableResult
    public func deleteEntry(metricID: String, entryID: String) async -> Bool {
        lastError = nil
        let previous = entriesByMetric[metricID] ?? []
        entriesByMetric[metricID] = previous.filter { $0.id != entryID }
        entryTotalByMetric[metricID] = max(0, (entryTotalByMetric[metricID] ?? 0) - 1)
        do {
            try await repository.deleteEntry(metricID: metricID, entryID: entryID)
            await load()
            return true
        } catch let err as HLError where err.shouldPersistToOutbox {
            // Durably queued: the removal stands (it WILL replay) and is no error.
            HLLog.ui.info("Custom-metric value delete waits in the outbox: \(LogSanitizer.redact(String(describing: err)))")
            return true
        } catch {
            // Permanent failure — put the row back so the list stays honest.
            entriesByMetric[metricID] = previous
            entryTotalByMetric[metricID] = previous.count
            applyError(error)
            return false
        }
    }

    // MARK: - Logout

    /// Drop every in-memory snapshot on logout so the next user never inherits
    /// the previous user's metrics or values.
    public func clearOnLogout() {
        metrics = []
        entriesByMetric = [:]
        entryTotalByMetric = [:]
        isLoading = false
        isLoadingEntries = false
        isReloading = false
        hasLoaded = false
        accountGeneration += 1
        resumeLoadWaiters()
        lastError = nil
        lastErrorWasDuplicateName = false
    }

    /// Test-only — populate the in-memory snapshots without a network round-trip
    /// so the logout-wipe suite can prove `clearOnLogout` purges the PHI.
    func seedForTesting(
        metrics: [CustomMetricDTO],
        entries: [String: [CustomMetricEntryDTO]] = [:]
    ) {
        self.metrics = metrics
        entriesByMetric = entries
        entryTotalByMetric = entries.mapValues(\.count)
    }

    // MARK: - Private

    /// Optimistic in-memory definition for an offline-queued create. Carries a
    /// temporary `optimistic-…` id so it never collides with a server id: the id
    /// its create carries, so a value logged before the sync finds the metric.
    /// The next online `load()` replaces the whole snapshot.
    private static func optimisticMetric(from body: CustomMetricCreate, id: String) -> CustomMetricDTO {
        let now = ISO8601DateFormatter().string(from: Date.now)
        return CustomMetricDTO(
            id: id,
            name: body.name,
            unit: body.unit,
            targetLow: body.targetLow,
            targetHigh: body.targetHigh,
            decimals: body.decimals,
            description: body.description,
            correlationEnabled: body.correlationEnabled,
            createdAt: now,
            updatedAt: now,
            latest: nil,
            entryCount: 0
        )
    }

    private func insertOptimisticEntry(from body: CustomMetricEntryCreate, id: String, metricID: String) {
        let unit = metric(id: metricID)?.unit ?? ""
        let optimistic = Self.optimisticEntry(from: body, id: id, metricID: metricID, unit: unit)
        entriesByMetric[metricID, default: []].insert(optimistic, at: 0)
        entriesByMetric[metricID]?.sort { $0.measuredAt > $1.measuredAt }
        entryTotalByMetric[metricID] = (entryTotalByMetric[metricID] ?? 0) + 1
        if hasLoaded { onMetricsDidChange?() }
    }

    /// Optimistic in-memory value for an offline-queued log. Same transient-
    /// placeholder contract as ``optimisticMetric(from:)``.
    private static func optimisticEntry(
        from body: CustomMetricEntryCreate,
        id: String,
        metricID: String,
        unit: String
    ) -> CustomMetricEntryDTO {
        CustomMetricEntryDTO(
            id: id,
            customMetricId: metricID,
            value: body.value,
            unit: unit,
            measuredAt: body.measuredAt,
            note: body.note,
            createdAt: ISO8601DateFormatter().string(from: Date.now)
        )
    }

    /// The visible error is localized copy, not a Swift description.
    /// `String(describing:)` printed the enum case (`notPersisted("…")`) onto a
    /// user-facing surface; the sanitized description belongs in the log line,
    /// where triage reads it. `HLError.userFacingText(for:)` resolves the
    /// sentence the user is owed.
    private func applyError(_ error: Error) {
        lastErrorWasDuplicateName = CustomMetricsRepository.isDuplicateName(error)
        HLLog.ui.error("Custom-metrics write failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = HLError.userFacingText(for: error)
    }
}
