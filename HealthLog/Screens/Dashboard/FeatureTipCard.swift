import SwiftUI
import TipKit

/// **A hint on Home** (#326) as the start page's one notice
/// (``HomeNoticeCard``). It waits while the day asks for something, and
/// ``FeatureTips/group`` hands out one at a time.
struct FeatureTipCard: View {
    @Environment(DailyDigestStore.self) private var store

    var body: some View {
        if store.shownAsks.isEmpty, let tip = FeatureTips.group.currentTip as? any FeatureTip {
            HomeNoticeCard(
                ask: tip.ask,
                onAction: { FeatureTips.close(tip) },
                onHide: { FeatureTips.close(tip) }
            )
        }
    }
}
