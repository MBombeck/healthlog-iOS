import Foundation
import Observation

/// Front-loads the composite Health Score for the dashboard tile and
/// the detail sheet. Pure server-rendering — score, band, delta, composition
/// and confidence come from the response and are never recomputed locally.
///
/// **v1.34.0 — the source moved.** The server rebuilt the score and the
/// flat client DTO now rides `GET /api/dashboard/snapshot` (`healthScore`);
/// `/api/analytics.healthScore` became the server's internal
/// `HealthScoreReport` and no longer decodes into ``HealthScore``. The store is
/// unchanged — ``AnalyticsRepository/healthScore(asOf:)`` reads the new wire.
///
/// **SWR adoption (F5/F6, v0.4.1):** mirrors `DashboardStore`'s shape —
/// cache-first emit then revalidate. The user-reported gap on iPhone 16 Pro
/// (medication-compliance card paints instantly while Health Score sits
/// multi-second blank) was a missing SWR adoption: every cold-launch fired
/// a fresh `/api/analytics` call after the tile mounted, with no cached
/// previous-session value to render in the meantime.
///
/// Falls back to direct-fetch when `swr` is `nil` (unit tests construct
/// the store without a coordinator); preserves the single-emit semantics
/// existing test expectations rely on.
@MainActor
@Observable
public final class HealthScoreStore {
    public private(set) var score: HealthScore? {
        didSet { onScoreDidChange?(score) }
    }

    /// **v0.15 companion-#3** — fires whenever the resolved `score` changes
    /// (cache emit, fresh fetch, logout-clear). `AppContainer+Widgets` chains
    /// onto this to refresh the App Group health-score-ring widget snapshot.
    /// Non-`@Observable` (plain closure) so it drives the widget side-effect
    /// without entering the view-observation graph.
    public var onScoreDidChange: (@MainActor (HealthScore?) -> Void)?

    public private(set) var lastFetched: Date?
    /// When the server gave the shown ``score``: now for a fresh answer, the
    /// cached row's age back for one from the disk (#366, F13).
    @ObservationIgnored public private(set) var scoreAsOf: Date?
    public private(set) var isLoading: Bool = false
    public private(set) var error: HLError?
    /// `true` while the visible payload was served from the SWR cache
    /// (`.cached` arm) and the revalidate is still in flight. Drives the
    /// "showing cached" badge on tile/detail surfaces.
    public private(set) var isShowingStaleCache: Bool = false
    /// The score's pillars as `/api/analytics` reports them: a value per
    /// scored pillar and the pillars withheld for safety signposting
    /// (web Health score panel). `nil` until ``loadPillars()`` answered, and
    /// after a failed read, which keeps the surfaces on the snapshot alone.
    ///
    /// #203: a snapshot from server 1.50 carries the pillars itself
    /// (``HealthScore/pillars``); the report then comes from there and
    /// `/api/analytics` is not read for it at all.
    public var pillarReport: HealthScorePillarReport? {
        if let rows = score?.pillars { return HealthScorePillarReport(snapshot: rows) }
        return analyticsPillarReport
    }

    /// The report `/api/analytics` answered, for a server without snapshot pillars.
    private var analyticsPillarReport: HealthScorePillarReport?
    /// Why the last ``loadPillars()`` failed, so the panel can offer a retry
    /// instead of a silent gap. `nil` after a read that answered, and
    /// whenever the snapshot carries the pillars.
    public var pillarError: HLError? {
        score?.pillars == nil ? analyticsPillarError : nil
    }

    private var analyticsPillarError: HLError?
    /// When the pillar report and the course last arrived.
    @ObservationIgnored private let detailFreshness = LoadFreshness()
    @ObservationIgnored private var pillarsInFlight: Task<Void, Never>?
    @ObservationIgnored private var historyInFlight: Task<Void, Never>?
    /// The score's daily course, oldest first (`/api/insights/score-history`,
    /// the web's route). `nil` until ``loadHistory()`` answered or after a
    /// failed read; empty when the server has no stored days.
    public private(set) var history: [Double]?

    /// The window the course covers, the one the web's tile and page open on.
    public nonisolated static let historyDays = 30

    private let repo: AnalyticsRepository
    private let swr: SWRCoordinator?

    /// Seams for the `+CompositionNotice` extension.
    var analyticsRepository: AnalyticsRepository {
        repo
    }

    var swrCoordinator: SWRCoordinator? {
        swr
    }

    func applyDismissedCompositionNotice() {
        score = score?.withCompositionNoticeDismissed()
    }

    public init(repo: AnalyticsRepository, swr: SWRCoordinator? = nil) {
        self.repo = repo
        self.swr = swr
    }

    public func load() async {
        // SWR-aware path — kicks in once `swr` is wired by `AppContainer`.
        // Falls back to direct fetch when nil (unit tests).
        // See `MedicationsStore.load`.
        defer {
            if isLoading {
                StoreEffectDiagnostics.recordRefusal(.loadInterrupted, store: .healthScore)
            }
            isLoading = false
        }
        guard let swr else {
            await loadDirect()
            return
        }
        // Reference repo via a local capture so the `@Sendable` closure
        // doesn't reach back into `self` (MainActor isolation).
        let repo = repo
        for await state in await swr.observe(.healthScore, decoding: HealthScore.self, fetch: {
            try await repo.healthScore()
        }) {
            switch state {
            case .empty:
                // First-ever load on this device, no cache yet. UI keeps
                // the skeleton; isLoading drives the spinner.
                isLoading = true
                error = nil
            case let .cached(value, age):
                // FIRST PAINT — sub-100ms when SwiftData is warm.
                scoreAsOf = Date().addingTimeInterval(-max(0, age))
                score = value
                lastFetched = Date()
                isShowingStaleCache = true
                isLoading = false
            case let .fresh(value):
                scoreAsOf = Date()
                score = value
                lastFetched = Date()
                isShowingStaleCache = false
                isLoading = false
                error = nil
            case let .failed(err, lastKnown):
                if let lastKnown {
                    score = lastKnown
                    isShowingStaleCache = true
                }
                isLoading = false
                error = err
            }
        }
    }

    /// Legacy direct-fetch path. Used when no SWR coordinator is injected
    /// (unit tests). Keeps the old single-emit semantics so existing test
    /// expectations against `score != nil` after `load()` still hold.
    private func loadDirect() async {
        isLoading = true
        error = nil
        defer { isLoading = false }
        do {
            let result = try await repo.healthScore()
            scoreAsOf = Date()
            score = result
            lastFetched = Date()
            isShowingStaleCache = false
        } catch let err as HLError {
            error = err
        } catch {
            self.error = .unknown(String(describing: error))
        }
    }

    public func refresh() async {
        await load()
    }

    /// Reads the pillar report. A failure keeps the last report and only
    /// sets ``pillarError``; the number itself never depends on it.
    ///
    /// #204: the route is the whole `/api/analytics` answer. A report
    /// that just arrived stands for the head and the sheet alike
    /// (``LoadFreshness``); `force` is the retry and the pull.
    public func loadPillars(force: Bool = false) async {
        // #203: the snapshot already answered.
        guard score?.pillars == nil else { return }
        // The read belongs to the store, not to the view that asked: a view
        // rebuilt mid-read joins it instead of cutting it off and asking again.
        if let pillarsInFlight {
            await pillarsInFlight.value
            return
        }
        // A server without a pillar block answers with none: that is an
        // answer too, and is not asked for again on every appearance.
        guard force || !recentlyAsked("pillars") else { return }
        let task = Task { await readPillars() }
        pillarsInFlight = task
        await task.value
        pillarsInFlight = nil
    }

    private func readPillars() async {
        do {
            analyticsPillarReport = try await repo.healthScorePillars()
            analyticsPillarError = nil
            detailFreshness.stamp("pillars")
        } catch is CancellationError {
            // A view that went away is not a failed read.
        } catch let err as HLError {
            analyticsPillarError = err
            detailFreshness.stamp("pillars.failed", untilNetworkReturns: true)
        } catch {
            analyticsPillarError = .unknown(String(describing: error))
            detailFreshness.stamp("pillars.failed", untilNetworkReturns: true)
        }
    }

    /// Answered within the return interval, or failed within the last half
    /// minute: a failing route is not asked again on every appearance. The
    /// brake after a failure ends when the network returns.
    private func recentlyAsked(_ key: String) -> Bool {
        detailFreshness.isFresh(key) || detailFreshness.isFresh("\(key).failed", within: 30)
    }

    /// Reads the course. A failure keeps the last course; the ring never
    /// depends on it.
    public func loadHistory(force: Bool = false) async {
        if let historyInFlight {
            await historyInFlight.value
            return
        }
        guard force || !recentlyAsked("history") else { return }
        let task = Task {
            do {
                history = try await repo.healthScoreHistory(days: Self.historyDays)
                detailFreshness.stamp("history")
            } catch {
                // No course is shown rather than a made-up one.
                detailFreshness.stamp("history.failed", untilNetworkReturns: true)
            }
        }
        historyInFlight = task
        await task.value
        historyInFlight = nil
    }

    public func clearOnLogout() {
        detailFreshness.forgetAll()
        history = nil
        analyticsPillarReport = nil
        analyticsPillarError = nil
        scoreAsOf = nil
        score = nil
        lastFetched = nil
        error = nil
        isShowingStaleCache = false
    }
}
