import SwiftUI

public extension View {
    /// The head of a page with a large title that lies on a stack: a metric, a
    /// lab marker, an own metric, a nutrient, a night, an ECG.
    ///
    /// The back button opens the bar's line anyway, so the page's actions
    /// stand in it, in a compact width too, and the ``HLTabHeader`` below
    /// carries the title alone, as a large title of the system stands. Once the
    /// title has scrolled under the bar the bar names the page.
    ///
    /// Hangs on the page (``HLPage``), not on its header. A tab root and a page
    /// of the Insights pager have no back button and take none of it.
    func hlPushedPageHead(_ title: LocalizedStringResource) -> some View {
        modifier(HLPushedPageHeadModifier(title: title))
    }

    /// The same for a page that is pushed in one place and stands in the
    /// Insights pager in another. Where it stands never changes.
    @ViewBuilder
    func hlPushedPageHead(_ title: LocalizedStringResource, isPushed: Bool) -> some View {
        if isPushed {
            hlPushedPageHead(title)
        } else {
            self
        }
    }
}

/// When the bar takes over the name. Pure, so the rule is tested.
enum HLPushedPageHead {
    /// The title's line under the page's top margin has gone.
    nonisolated static let titleBottom: CGFloat = HLLayout.pageTop + HLTabHeaderMetrics.titleLineHeight

    nonisolated static func barNamesPage(scrolled: CGFloat) -> Bool {
        scrolled >= titleBottom
    }
}

private struct HLPushedPageHeadModifier: ViewModifier {
    let title: LocalizedStringResource
    @State private var barNamesPage = false
    /// A page the regular detail keeps mounted behind the chosen one gives
    /// the bar nothing (``HLPageActions``).
    @Environment(\.hlShellPlaceIsFront) private var isFront
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content
            .environment(\.hlTabHeaderActionPlacement, .pushedBar)
            .navigationBarTitleDisplayMode(.inline)
            .onScrollGeometryChange(for: Bool.self) {
                HLPushedPageHead.barNamesPage(scrolled: $0.contentOffset.y + $0.contentInsets.top)
            } action: { _, now in
                barNamesPage = now
            }
            .toolbar {
                if isFront, barNamesPage {
                    ToolbarItem(placement: .principal) {
                        Text(verbatim: HLTabHeaderTitle.resolved(title, locale: locale))
                            .hlText(.areaHeader)
                            .lineLimit(1)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
    }
}
