import SwiftUI

/// What the timeline still lacks, folded away under the board behind one
/// quiet link: one row per empty lane, its sentence and what to do about it.
/// A tap leads to where the lane is filled. Nothing stands here while no
/// lane is empty or the server named none.
struct TimelineGapsSection: View {
    let gaps: [TimelineGap]
    let open: (TimelineGap) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    var body: some View {
        if !gaps.isEmpty {
            VStack(spacing: HLSpace.sm) {
                HLLinkButton("timeline.gaps.title", isExpanded: isExpanded) {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { isExpanded.toggle() }
                }
                .accessibilityIdentifier("timeline.gaps")
                if isExpanded {
                    HLCard(layout: .rows) {
                        ForEach(gaps) { gap in
                            HLRowButton { open(gap) } label: {
                                HLRow(
                                    title: Text(verbatim: gap.sentence),
                                    detail: Text(verbatim: gap.step),
                                    accessory: .chevron
                                ) {
                                    HLRowGlyph(symbol: gap.symbol)
                                }
                            }
                            .accessibilityIdentifier("timeline.gaps.\(gap.rawValue)")
                        }
                    }
                    .frame(maxWidth: HLLayout.readableWidth)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

extension AppRouter {
    /// Leads from an empty lane to where it is filled. The turned full
    /// screen goes first, as for a link: the target stands under it. The
    /// life-event form is the page's own and opens there.
    func openTimelineGap(_ target: TimelineGap.Target) {
        switch target {
        case .addLifeEvent:
            break
        case .integrations:
            timeline.leaveAcrossForLink()
            requestSettingsIntegrations()
        case let .section(destination):
            timeline.leaveAcrossForLink()
            openSidebarDestination(destination)
        }
    }
}
