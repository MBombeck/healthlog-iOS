import SwiftUI

/// Opens the page of a score a widget ring was tapped for
/// (`healthlog://score/<ring>`, #379): on Home, as a tap on that ring in
/// the score row does. It sits on the page and not on the row, because the
/// row can be hidden and a link must still arrive.
struct TodayScoreLink: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(DerivedInsightsStore.self) private var derivedStore
    @State private var detail: InsightsScoreCardDetail?

    func body(content: Content) -> some View {
        content
            .onChange(of: router.edge(router.pendingScore), initial: true) { _, _ in
                guard let ring = router.consumePendingScore() else { return }
                TodayScoreDetail.open(TodayScoreTile.Score(ring), store: derivedStore, router: router) { detail = $0 }
            }
            .sheet(item: $detail) { detail in
                InsightsScoreDetailRoute(
                    detail: detail,
                    onSelectMetric: { router.selectInsightsMetric($0) },
                    onSelectMood: { router.selectInsightsSpecial(.mood) }
                )
            }
    }
}
