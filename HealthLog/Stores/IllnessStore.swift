import Foundation
import Observation

public enum IllnessDayLogTimelineState: Sendable, Equatable {
    case loading
    case error
    case empty
    case loaded([IllnessDayLogDTO])
}

/// `@MainActor @Observable` store backing the native illness / condition-journal
/// surfaces (v1.18.1 `W-B`). Loads episodes + per-episode day-logs + the
/// server-computed correlation / insights via ``IllnessRepository``, and drives
/// optimistic episode add / resolve / delete.
///
/// **Default-ON (v1.18.3).** The surface is shown unless the user disabled the
/// module (`ModuleGate.isEnabled(.illness) == false`). A `403 illness.disabled`
/// flips ``isDisabled`` so the surface renders the re-enable / disabled state
/// instead of an error.
///
/// **Render-only derived.** The store NEVER recomputes a baseline, a deviation,
/// or a recovery gap. It pattern-matches `correlation.status` (`ok` → render
/// `value`; `insufficient` → render "still learning"). Correlation + insights
/// are tolerated DEFENSIVELY (empty / 404 / not-yet-deployed → a calm "not
/// enough data yet" state, never a crash).
///
/// **Delete-undo is lossless (v1.18.3).** The delete is an idempotent
/// soft-delete; undo calls `POST …/restore`, recovering the SAME episode id +
/// its day-logs + note intact. The optimistic delete still rolls back on a write
/// failure.
@MainActor
@Observable
public final class IllnessStore {
    public private(set) var episodes: [IllnessEpisodeDTO] = []
    public private(set) var selectedEpisode: IllnessEpisodeDTO?
    /// Day-logs for the selected episode, keyed by `YYYY-MM-DD`. Populated from
    /// the v1.18.3 list route on ``select(_:)`` (full history), then kept fresh
    /// by ``upsertDayLog(episodeId:_:)``. Sorted for display by the view.
    public private(set) var dayLogsByDate: [String: IllnessDayLogDTO] = [:]
    /// The server-computed `Derived<T>` for the selected episode, or `nil` while
    /// loading / unavailable.
    public private(set) var correlation: IllnessCorrelationDTO?
    public private(set) var insights: IllnessInsightsDTO?
    /// The insights request is running; the screen shows its loading state
    /// until the first answer.
    public private(set) var isLoadingInsights = false
    /// At least one insights request has finished, either way.
    public private(set) var hasLoadedInsights = false
    /// Why the last insights request failed, `nil` after a good one. The
    /// summary already shown stays.
    public private(set) var insightsError: HLError?
    /// Counts insights requests, so an older answer cannot overwrite a newer one.
    private var insightsRequest = 0
    /// The same for the two reads of the selected episode. Beside the list a
    /// tap on another row starts them again while the first ones still run,
    /// and the end of an old one, its cancellation included, says nothing
    /// about the episode on screen.
    private var dayLogsRequest = 0
    private var correlationRequest = 0
    public private(set) var dayLogTimelineState: IllnessDayLogTimelineState = .empty

    public private(set) var isLoading = false
    public private(set) var isLoadingCorrelation = false
    /// True after a `403 illness.disabled` — the module is OFF (not opted in).
    public private(set) var isDisabled = false
    public private(set) var lastError: String?
    /// True when the last resolve failed because the episode is CHRONIC_ONGOING.
    public private(set) var lastErrorWasChronicNoResolve = false

    private let repository: IllnessRepository
    private let undo: UndoCoordinator?
    private var isReloading = false

    public init(repository: IllnessRepository, undo: UndoCoordinator? = nil) {
        self.repository = repository
        self.undo = undo
    }

    // MARK: - Derived helpers (computed; render helpers)

    /// True while at least one episode is open (unresolved) — drives the
    /// rest-mode annotation across the dashboard / recovery / streaks / coach
    /// (each gated by `isEnabled(.illness)` AND this flag).
    public var hasActiveEpisode: Bool {
        episodes.contains(where: \.isActive)
    }

    /// Active (unresolved) episodes, newest-first by onset (server order).
    public var activeEpisodes: [IllnessEpisodeDTO] {
        episodes.filter(\.isActive)
    }

    /// Resolved episodes, newest-first by onset (server order).
    public var resolvedEpisodes: [IllnessEpisodeDTO] {
        episodes.filter { !$0.isActive }
    }

    /// Whether an illness that is not chronic is open, from a fresh read that
    /// leaves the store's own state alone. `nil` when the list could not be
    /// read; `false` while the module is off.
    func hasOpenNonChronicEpisode() async -> Bool? {
        do {
            return try await repository.episodes(includeResolved: false)
                .contains { $0.isActive && $0.lifecycle != .chronicOngoing }
        } catch {
            return IllnessRepository.isIllnessDisabled(error) ? false : nil
        }
    }

    // MARK: - Load

    /// Load the episode list. No-op while a reload is already in flight. A `403
    /// illness.disabled` flips ``isDisabled``.
    public func load(includeResolved: Bool = true) async {
        guard !isReloading else { return }
        isReloading = true
        isLoading = true
        defer {
            isLoading = false
            isReloading = false
        }
        do {
            episodes = try await repository.episodes(includeResolved: includeResolved)
            isDisabled = false
            lastError = nil
        } catch {
            applyError(error)
        }
    }

    /// Load the cross-episode insights summary. Recovery-gap computation stays
    /// opt-in and is requested only by the dedicated analysis destination.
    public func loadInsights(
        windowDays: Int? = nil,
        includeRecoveryGap: Bool = false
    ) async {
        // `.task` and pull-to-refresh can overlap; only the newest request
        // writes its outcome and ends the loading state.
        insightsRequest &+= 1
        let request = insightsRequest
        isLoadingInsights = true
        let outcome: Result<IllnessInsightsDTO, Error>
        do {
            outcome = try await .success(repository.insights(
                windowDays: windowDays,
                includeRecoveryGap: includeRecoveryGap
            ))
        } catch {
            outcome = .failure(error)
        }
        guard request == insightsRequest else { return }
        isLoadingInsights = false
        switch outcome {
        case let .success(value):
            insights = value
            insightsError = nil
            hasLoadedInsights = true
        case let .failure(error):
            // A cancelled request (the screen went away) says nothing about the
            // server and leaves the state as it was.
            if error is CancellationError || (error as? HLError) == .canceled { return }
            hasLoadedInsights = true
            if IllnessRepository.isIllnessDisabled(error) {
                applyError(error)
            } else if case let HLError.server(status, _, _) = error, status == 404 {
                // A server without the insights route has nothing to show,
                // which is the calm empty state, not a failure.
                insights = nil
                insightsError = nil
            } else {
                // A failed refresh keeps the summary already on screen.
                insightsError = (error as? HLError) ?? .unknown(String(describing: error))
            }
        }
    }

    /// Select an episode + load its FULL day-log timeline (v1.18.3 list route) +
    /// the server-computed correlation. The correlation is tolerated defensively.
    public func select(_ episode: IllnessEpisodeDTO) async {
        selectedEpisode = episode
        correlation = nil
        // Clear FIRST so the timeline never shows a sibling episode's rows (QA
        // C-M1 cross-episode collision), then load the full history from the
        // v1.18.3 list endpoint (replacing the previous partial/empty timeline).
        dayLogsByDate = [:]
        await loadDayLogs(episodeId: episode.id)
        guard selectedEpisode?.id == episode.id else { return }
        await loadCorrelation(episodeId: episode.id)
    }

    /// Load the episode's full day-log history and preserve honest presentation
    /// states: a request failure must never masquerade as an empty timeline.
    public func loadDayLogs(episodeId: String) async {
        // An episode still waiting to go out has no history on the server.
        guard !OutboxQueue.isProvisionalEntityID(episodeId) else {
            dayLogTimelineState = dayLogsByDate.isEmpty ? .empty : .loaded(dayLogsByDate.values.sorted { $0.date > $1.date })
            return
        }
        dayLogsByDate = [:]
        dayLogTimelineState = .loading
        dayLogsRequest += 1
        let request = dayLogsRequest
        do {
            let list = try await repository.dayLogs(episodeId: episodeId)
            guard request == dayLogsRequest else { return }
            var map: [String: IllnessDayLogDTO] = [:]
            for log in list.dayLogs {
                map[log.date] = log
            }
            dayLogsByDate = map
            let sorted = map.values.sorted { $0.date > $1.date }
            dayLogTimelineState = sorted.isEmpty ? .empty : .loaded(sorted)
        } catch {
            guard request == dayLogsRequest, !ChartLabOverlayModel.isCancellation(error) else { return }
            if IllnessRepository.isIllnessDisabled(error) {
                applyError(error)
            } else {
                dayLogTimelineState = .error
            }
        }
    }

    /// Load the per-episode `Derived<T>` correlation. Tolerates empty / 404 /
    /// not-yet-deployed (leaves `correlation == nil` → "not enough data yet").
    public func loadCorrelation(episodeId: String) async {
        guard !OutboxQueue.isProvisionalEntityID(episodeId) else { return }
        isLoadingCorrelation = true
        correlationRequest += 1
        let request = correlationRequest
        defer { if request == correlationRequest { isLoadingCorrelation = false } }
        do {
            let answer = try await repository.correlation(episodeId: episodeId)
            guard request == correlationRequest else { return }
            correlation = answer
        } catch {
            guard request == correlationRequest, !ChartLabOverlayModel.isCancellation(error) else { return }
            if IllnessRepository.isIllnessDisabled(error) {
                applyError(error)
            } else {
                correlation = nil
            }
        }
    }

    /// Fetch the day-log for a date (pre-fills the log-day sheet). Returns `nil`
    /// when nothing is logged that day. Throws so the sheet can degrade.
    public func dayLog(episodeId: String, date: String) async throws -> IllnessDayLogDTO? {
        guard !OutboxQueue.isProvisionalEntityID(episodeId) else { return dayLogsByDate[date] }
        return try await repository.dayLog(episodeId: episodeId, date: date)
    }

    // MARK: - Episode writes

    /// Create an episode, then reload. Returns the created episode. One that
    /// waits for a connection is created too: it stands in the list and takes
    /// days, edits and a delete until the server's row replaces it.
    @discardableResult
    public func createEpisode(_ body: IllnessEpisodeCreate) async -> IllnessEpisodeDTO? {
        lastError = nil
        let id = OutboxQueue.makeProvisionalEntityID()
        do {
            switch try await WriteDelivery.of({ try await repository.createEpisode(body, clientEntityId: id) }) {
            case let .sent(created):
                await load()
                return created
            case .queued:
                let waiting = IllnessEpisodeDTO(queued: body, id: id)
                episodes.insert(waiting, at: episodes.firstIndex { $0.onsetAt <= waiting.onsetAt } ?? episodes.endIndex)
                return waiting
            }
        } catch {
            applyError(error)
            return nil
        }
    }

    /// Update an episode, then reload. Returns `true` on success.
    @discardableResult
    public func updateEpisode(id: String, _ patch: IllnessEpisodePatch) async -> Bool {
        lastError = nil
        do {
            switch try await WriteDelivery.of({ try await repository.updateEpisode(id: id, patch) }) {
            case let .sent(updated):
                if selectedEpisode?.id == id { selectedEpisode = updated }
                await load()
            case .queued:
                showQueued(id) { $0.applying(patch) }
            }
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Resolve an episode (`PATCH …/resolve`), then reload. Returns `true` on
    /// success. A CHRONIC_ONGOING episode 422s → ``lastErrorWasChronicNoResolve``.
    @discardableResult
    public func resolveEpisode(id: String, resolvedAt: String? = nil) async -> Bool {
        lastError = nil
        lastErrorWasChronicNoResolve = false
        do {
            switch try await WriteDelivery.of({ try await repository.resolveEpisode(id: id, resolvedAt: resolvedAt) }) {
            case let .sent(resolved):
                if selectedEpisode?.id == id { selectedEpisode = resolved }
                await load()
            case .queued:
                showQueued(id) { $0.resolved(at: resolvedAt ?? Date.now.ISO8601Format()) }
            }
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    /// Optimistically remove an episode + surface a `HLUndoToast`. The episode is
    /// dropped from the in-memory list immediately; the server soft-delete fires
    /// in the background. Tapping undo calls `POST …/restore` (v1.18.3), which
    /// recovers the SAME id + its day-logs + note intact (lossless). Letting the
    /// window expire makes the deletion stand.
    public func deleteEpisode(_ episode: IllnessEpisodeDTO, undoMessage: String) async {
        lastError = nil
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }) else { return }
        let removed = episodes.remove(at: index)

        undo?.enqueue(message: undoMessage) { [weak self] in
            await self?.restore(removed)
        }

        do {
            // A delete that waits stands like one that landed: brought back into
            // the list, the episode would take more days and then vanish with
            // them once the delete goes out. Undo queues the restore behind it.
            _ = try await WriteDelivery.of { try await repository.deleteEpisode(id: episode.id) }
        } catch {
            if episodes.firstIndex(where: { $0.id == removed.id }) == nil {
                episodes.insert(removed, at: min(index, episodes.count))
            }
            undo?.dismiss(reason: .cancelled)
            applyError(error)
        }
    }

    /// Undo path for a deleted episode: `POST …/restore` recovers the SAME id +
    /// its day-logs + note intact (v1.18.3 — lossless, a pure `deletedAt` flip).
    /// Best-effort; on success the episode list is reloaded, on failure an error
    /// is surfaced.
    private func restore(_ episode: IllnessEpisodeDTO) async {
        lastError = nil
        do {
            switch try await WriteDelivery.of({ try await repository.restore(id: episode.id) }) {
            case .sent:
                await load()
            case .queued:
                guard !episodes.contains(where: { $0.id == episode.id }) else { return }
                episodes.insert(episode, at: episodes.firstIndex { $0.onsetAt <= episode.onsetAt } ?? episodes.endIndex)
            }
        } catch {
            applyError(error)
        }
    }

    // MARK: - Day-log upsert

    /// Upsert a day-log for the selected episode, then refresh that day's cache.
    /// Returns `true` on success.
    @discardableResult
    public func upsertDayLog(episodeId: String, _ body: IllnessDayLogUpsert) async -> Bool {
        lastError = nil
        do {
            let stored: IllnessDayLogDTO = switch try await WriteDelivery.of({
                try await repository.upsertDayLog(episodeId: episodeId, body)
            }) {
            case let .sent(answer): answer
            case .queued: IllnessDayLogDTO(queued: body, episodeId: episodeId, replacing: dayLogsByDate[body.date])
            }
            dayLogsByDate[stored.date] = stored
            let sorted = dayLogsByDate.values.sorted { $0.date > $1.date }
            dayLogTimelineState = .loaded(sorted)
            return true
        } catch {
            applyError(error)
            return false
        }
    }

    // MARK: - Logout

    /// Drop every in-memory snapshot on logout so the next user never inherits
    /// the previous user's episodes.
    public func clearOnLogout() {
        dayLogsRequest += 1
        correlationRequest += 1
        episodes = []
        selectedEpisode = nil
        dayLogsByDate = [:]
        correlation = nil
        insights = nil
        dayLogTimelineState = .empty
        isLoading = false
        isLoadingCorrelation = false
        isReloading = false
        isDisabled = false
        lastError = nil
        lastErrorWasChronicNoResolve = false
    }

    /// Test-only — populate the in-memory episode + day-log snapshots without a
    /// network round-trip, so the logout-wipe suite can prove `clearOnLogout`
    /// purges the PHI. Production reaches this state only through ``load()`` /
    /// ``select(_:)``.
    func seedForTesting(
        episodes: [IllnessEpisodeDTO],
        selected: IllnessEpisodeDTO? = nil,
        dayLogsByDate: [String: IllnessDayLogDTO] = [:]
    ) {
        self.episodes = episodes
        selectedEpisode = selected
        self.dayLogsByDate = dayLogsByDate
        let sorted = dayLogsByDate.values.sorted { $0.date > $1.date }
        dayLogTimelineState = sorted.isEmpty ? .empty : .loaded(sorted)
    }

    // MARK: - Private

    /// Shows an edit that waits for a connection.
    private func showQueued(_ id: String, _ edit: (IllnessEpisodeDTO) -> IllnessEpisodeDTO) {
        if let index = episodes.firstIndex(where: { $0.id == id }) { episodes[index] = edit(episodes[index]) }
        if let selected = selectedEpisode, selected.id == id { selectedEpisode = edit(selected) }
    }

    /// The visible error is localized copy, not a Swift description.
    /// `String(describing:)` printed the enum case (`notPersisted("…")`) onto a
    /// user-facing surface; the sanitized description belongs in the log line,
    /// where triage reads it. `HLError.userFacingText(for:)` resolves the
    /// sentence the user is owed.
    private func applyError(_ error: Error) {
        if IllnessRepository.isIllnessDisabled(error) {
            isDisabled = true
            episodes = []
            selectedEpisode = nil
            dayLogsByDate = [:]
            correlation = nil
            insights = nil
            dayLogTimelineState = .empty
            lastError = nil
            lastErrorWasChronicNoResolve = false
            return
        }
        lastErrorWasChronicNoResolve = IllnessRepository.isChronicNoResolve(error)
        HLLog.ui.error("Illness write failed: \(LogSanitizer.redact(String(describing: error)))")
        lastError = HLError.userFacingText(for: error)
    }
}
