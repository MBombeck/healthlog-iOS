import Foundation
import Observation

/// `@Observable` wrapper over `DerivedMetricsRepository`. Hydrates the derived
/// re-frames block on the Insights overview — the server-computed wellness
/// scores + age/HRV re-frames, each with its coverage / confidence /
/// provenance envelope (award-tier transparency, web `vitals-dashboard.tsx` +
/// `wellness-scores.tsx` parity).
///
/// The store surfaces ONLY the envelopes the server returns;
/// it never fabricates a band or score. An `insufficient` envelope is kept
/// (the card renders its gating state) but is NOT presented as a value; a
/// `404`/`422` arm is dropped entirely (the metric simply does not appear).
///
/// **Server-derived.** Pure server compute, no on-device fallback.
@MainActor
@Observable
public final class DerivedInsightsStore {
    /// The derived metric ids the overview block surfaces, in display order.
    /// The composite scores lead (the "Whoop/Oura" wellness bar), then the
    /// age/HRV re-frames. Forward-compatible: an id the server's closed
    /// registry rejects 422s → the repo drops it → it simply does not appear.
    public nonisolated static let surfacedMetrics: [String] = [
        "READINESS",
        "SLEEP_SCORE",
        "RECOVERY_SCORE",
        "STRESS_SCORE",
        "STRAIN_SCORE",
        "FITNESS_AGE",
        // "Signale des Tages" (transparent deviation COUNT, NOT a score,
        // NOT AI). Rendered as an honest count card, never a ring. Fetched here
        // so the same batch round-trip carries it; the overview partitions it
        // out of the ring-card lane.
        "COINCIDENT_DEVIATION",
        "VASCULAR_AGE_DELTA",
        "HRV_BALANCE"
    ]

    public private(set) var metrics: [DerivedMetricDTO] = []

    /// `true` once ``load(force:)`` ran this session. ``restoreFromCache()``
    /// fills ``metrics`` without it.
    public private(set) var hasLoaded: Bool = false

    /// The read ``restoreFromCache()`` starts when the restored grid still
    /// waits for today's scores (wo-173). Held so logout cancels it and tests
    /// can await it.
    @ObservationIgnored private(set) var launchRevalidation: Task<Void, Never>?

    // MARK: - Same-Time-Baseline

    /// The latest `SAME_TIME_BASELINE` envelope per type, kept OUT of
    /// ``metrics``. Per type, because the pager builds the neighbours of the
    /// page on screen: with one slot the steps page would show the figures of
    /// the page beside it.
    ///
    /// Two reasons it does not ride the overview grid: it is per-type (the grid
    /// is per-id), and it must be read through the uncached single route
    /// because its numbers move every hour. `nil` means "not read yet / route
    /// absent"; a gated envelope is a VALUE here, not an absence — the card
    /// renders `learning_usual_day` and `no_intraday_today` as honest states.
    public private(set) var sameTimeBaselines: [SameTimeBaselineType: DerivedMetricDTO] = [:]

    public private(set) var isLoading: Bool = false
    /// `true` while the server is still computing at least one
    /// surfaced score out of band (any envelope returned `revalidating: true`)
    /// and a bounded in-session re-poll is scheduled. Lets the overview show a
    /// calm "Einschätzung wird erstellt…" placeholder during the warm window
    /// instead of an empty block — mirrors ``NarrativeStore/warming``. Cleared
    /// the moment the grid settles (no envelope still warming) or the re-poll
    /// cap is hit.
    public private(set) var warming: Bool = false

    private let repo: DerivedMetricsRepository

    /// Number of warm re-polls already issued this session (capped so
    /// a never-warming server can't loop forever). Reset once the grid settles.
    private var revalidatePolls: Int = 0
    /// The pending warm re-poll, held so logout can cancel it.
    ///
    /// N5.2 (v0.14.8 tech audit) — a SINGLE handle is correct here (unlike
    /// `NarrativeStore`, which polls per period): this store has exactly one
    /// load scope (the whole batch grid), so the newest schedule legitimately
    /// supersedes any prior one. Cancellation relies on `clearOnLogout()`,
    /// which IS wired into the logout cascade
    /// (`AppContainer+Logout` → `serverStatsStores.derivedMetrics`).
    private var revalidateTask: Task<Void, Never>?
    /// Re-poll cap + delay for the warm-in-flight case (mirrors NarrativeStore).
    private static let maxRevalidatePolls = 3
    private static let revalidatePollDelay: Duration = .seconds(4)

    public init(repo: DerivedMetricsRepository) {
        self.repo = repo
    }

    /// Only the `status == "ok"` envelopes, ordered by ``surfacedMetrics``.
    /// These are the values the derived block actually renders. `insufficient`
    /// envelopes are intentionally NOT presented as values (honest-only) — the
    /// block self-suppresses a metric with no computable value rather than
    /// painting a "track more days" row on the dense overview (the per-metric
    /// page is the home for the gating nudge).
    public var presentable: [DerivedMetricDTO] {
        let order = Dictionary(
            uniqueKeysWithValues: Self.surfacedMetrics.enumerated().map { ($1, $0) }
        )
        return metrics
            .filter { $0.isOK && $0.value != nil }
            .sorted { (order[$0.metric] ?? .max) < (order[$1.metric] ?? .max) }
    }

    /// Paints the score head from today's cached grid before anyone opens
    /// Insights: a disk read. No request, unless the stored grid still waits
    /// for today's scores (read before the night was uploaded, possibly by
    /// an older build): then one read follows in the background, and the
    /// painted tiles stand until its answer replaces them.
    ///
    /// Without it the store was empty until the overview's first `load()`
    /// came back, so the rings stood a moment after the page. A no-op once a
    /// grid is held or a load has run (the load's answer wins), and when no
    /// row of today is stored (the key carries the Berlin day: yesterday's
    /// scores never paint as today's).
    public func restoreFromCache() async {
        guard metrics.isEmpty, !hasLoaded else { return }
        let cached = await repo.cachedBatch(Self.surfacedMetrics)
        guard let cached, !cached.isEmpty, metrics.isEmpty, !hasLoaded else { return }
        metrics = cached
        if cached.contains(where: \.awaitsTodaysScore) {
            launchRevalidation?.cancel()
            launchRevalidation = Task { [weak self] in
                await self?.load()
            }
        }
    }

    /// Reads the grid. Cache-first: a row of today younger than ten minutes
    /// answers without a request, unless it still waits for today's scores
    /// (wo-173). `force` (pull to refresh) always asks the server.
    ///
    /// Calm by design: the tiles held (or today's row, painted first when
    /// nothing is held) stay until the answer replaces them, and a failed
    /// read keeps them. There is no empty in-between.
    public func load(force: Bool = false) async {
        hasLoaded = true
        isLoading = true
        defer { isLoading = false }
        if metrics.isEmpty, let cached = await repo.cachedBatch(Self.surfacedMetrics), !cached.isEmpty, metrics.isEmpty {
            metrics = cached
        }
        // v0.12 next — ONE batched request for the whole grid instead of a
        // per-metric fan-out (the server-flagged Prisma-pool starvation). Falls
        // back to the per-id path internally on a 404/422.
        guard let fresh = await repo.fetchBatchIfAnswered(Self.surfacedMetrics, forceRevalidate: force) else {
            // The read failed and nothing of today is stored: keep what is held.
            return
        }
        if fresh != metrics { metrics = fresh }

        // Warm-in-flight re-poll. On a cold first-login session the
        // daily derived compute may not have landed yet: the server returns the
        // envelopes with `revalidating: true` (no value / no assessment) while
        // it warms them out of band. Settling here would freeze the empty
        // overview until the next Berlin-day rollover, so instead we mark the
        // block as warming + schedule a short-delay re-poll (capped) so a
        // freshly-warmed grid appears in the SAME session.
        let stillWarming = fresh.contains { $0.revalidating == true }
        if stillWarming, revalidatePolls < Self.maxRevalidatePolls {
            revalidatePolls += 1
            warming = true
            revalidateTask?.cancel()
            revalidateTask = Task { [weak self] in
                try? await Task.sleep(for: Self.revalidatePollDelay)
                if Task.isCancelled { return }
                await self?.load()
            }
        } else {
            // Settled (nothing warming, or the re-poll cap is hit): drop the
            // warming flag + reset the poll counter for the next cold load.
            warming = false
            revalidatePolls = 0
            revalidateTask?.cancel()
            revalidateTask = nil
        }
    }

    /// Pull to refresh: asks the server whatever the stored row's age.
    public func refresh() async {
        await load(force: true)
    }

    // MARK: - Same-Time-Baseline

    /// Reads the Same-Time-Baseline for one cumulative type through the
    /// uncached single route.
    ///
    /// Reads every time it is called; how often a page that comes back asks is
    /// the page's matter (``SameTimeBaselineLoad``).
    ///
    /// A gated envelope is kept, not discarded — `learning_usual_day` and
    /// `no_intraday_today` are the normal, honest states of many accounts and
    /// the card renders them. A `404`/`422` (route absent / id rejected)
    /// clears the slot. A read that got no answer (offline, or cut off because
    /// the page went away) keeps what is there while it is still today's.
    /// None of them renders as an error.
    ///
    /// Returns whether the server answered (``LoadFreshness/arrived(despite:)``).
    @discardableResult
    public func loadSameTimeBaseline(type: SameTimeBaselineType = .default) async -> Bool {
        do {
            sameTimeBaselines[type] = try await repo.fetchSameTimeBaseline(type: type)
            return true
        } catch {
            let arrived = LoadFreshness.arrived(despite: error)
            if arrived || sameTimeBaselines[type].map({ Self.isOfToday($0) }) == false {
                sameTimeBaselines[type] = nil
            }
            return arrived
        }
    }

    /// Whether a held envelope may stand through a read without an answer: its
    /// figures are of the running day in the profile's own zone. A gate names
    /// no figure of a day.
    nonisolated static func isOfToday(_ held: DerivedMetricDTO, now: Date = .now) -> Bool {
        guard let value = held.value else { return true }
        guard let zone = value.timezone.flatMap(TimeZone.init(identifier:)) else { return false }
        return value.dateKey == IntradayPulseMath.dayKey(for: now, in: zone)
    }

    /// Issue-2 — fetch ONE derived envelope through the per-id route
    /// (`GET /api/insights/derived?metric=<ID>`), which carries the per-score
    /// `assessment` ("Einschätzung"). The overview grid uses the BATCH route,
    /// and the server returns `assessment: null` on the batch by design (it
    /// skips the assessment cost on a multi-item grid read). So the wellness
    /// detail sheet must re-read the single route to obtain the deterministic
    /// assessment text. Best-effort: `nil` on a 404/422/transport error (the
    /// sheet falls back to whatever the batch DTO already carried).
    public func fetchSingle(metric: String) async -> DerivedMetricDTO? {
        try? await repo.fetch(metric: metric)
    }

    /// The score page of `metric` on `day` (`nil`: the newest scored day),
    /// feature `insights.score-detail-v2`. `nil` on any failure.
    public func fetchDetail(metric: String, day: String?) async -> ScoreDetail? {
        try? await repo.fetchDetail(metric: metric, day: day)
    }

    /// The score's stored days over the last `days`, oldest first; `nil` on
    /// any failure.
    public func scoreHistory(score: String, days: Int) async -> [ScoreDayPoint]? {
        do {
            return try await repo.scoreHistory(score: score, days: days)
        } catch {
            return nil
        }
    }

    public func clearOnLogout() {
        revalidateTask?.cancel()
        revalidateTask = nil
        launchRevalidation?.cancel()
        launchRevalidation = nil
        revalidatePolls = 0
        warming = false
        metrics = []
        hasLoaded = false
        sameTimeBaselines = [:]
    }
}
