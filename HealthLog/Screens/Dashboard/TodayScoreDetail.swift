import SwiftUI

/// **Where a score on Home leads: its own page**, the sheet every score
/// shares (``InsightsScoreDetailRoute``). The score row of Home D and the
/// first cards of the start page without it (the health score's ring, last
/// night, today different) open the same sheet the same way.
@MainActor
enum TodayScoreDetail {
    /// The page a tap on `score` opens: the health score's own, else the
    /// derived score's, from the Insights read when it holds it or from a
    /// single read. `nil` when the server has no such score to show; the
    /// caller then opens the Insights overview, where the score's tile stands.
    static func detail(
        for score: TodayScoreTile.Score,
        in store: DerivedInsightsStore
    ) async -> InsightsScoreCardDetail? {
        guard let metric = score.derivedMetric else { return score == .health ? .healthScore : nil }
        if let known = store.metrics.first(where: { $0.metric == metric }) {
            return .derived(known)
        }
        return await store.fetchSingle(metric: metric).map { .derived($0) }
    }

    /// Opens `score`'s page through `show`, or the Insights overview without one.
    static func open(
        _ score: TodayScoreTile.Score,
        store: DerivedInsightsStore,
        router: AppRouter,
        show: @escaping (InsightsScoreCardDetail) -> Void
    ) {
        switch score {
        case .health:
            show(.healthScore)
            return
        // Server 1.51: the dose ring and the cycle ring lead to their own
        // pages, as on the web.
        case .medications:
            router.apply(.medications, isAuthenticated: true)
            return
        case .cycle:
            router.apply(.cycle, isAuthenticated: true)
            return
        case .sleep, .readiness, .recovery:
            break
        }
        Task {
            if let detail = await detail(for: score, in: store) {
                show(detail)
            } else {
                router.requestInsightsOverview()
            }
        }
    }
}
