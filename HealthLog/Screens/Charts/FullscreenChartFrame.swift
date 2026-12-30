import SwiftUI

/// **The frame of every chart on the whole screen** (#267): the title and
/// the cross, the chart over the free area, the period bar of the page it
/// opened from, and the one place where the phone may turn. The metric cover
/// (``FullscreenChartCover``) and the course of a lab marker, an own metric
/// and a nutrient stand in it alike.
///
/// `period` is `nil` for a page with one fixed window (a nutrient's days).
/// Where the chosen period holds no two readings the frame says so and keeps
/// the bar, so the way back to a fuller period stays in reach.
struct FullscreenChartFrame<Plot: View, Period: HLRangeOption>: View where Period.AllCases: RandomAccessCollection {
    let title: String
    let period: Binding<Period>?
    let hasCourse: Bool
    /// "Stand 14:32" while the chart shows a stored state (``StoredStateLine``).
    let age: String?
    /// Lets the phone turn while the cover is up and brings it back upright
    /// when it goes. The scene's orientation policy in the app; a test hands
    /// in a recorder.
    let allowsLandscape: @MainActor (Bool) -> Void
    private let plot: Plot

    init(
        title: String,
        period: Binding<Period>?,
        hasCourse: Bool,
        age: String? = nil,
        allowsLandscape: @escaping @MainActor (Bool) -> Void = { FullscreenChartOrientation.apply($0) },
        @ViewBuilder plot: () -> Plot
    ) {
        self.title = title
        self.period = period
        self.hasCourse = hasCourse
        self.age = age
        self.allowsLandscape = allowsLandscape
        self.plot = plot()
    }

    var body: some View {
        // The sheet scaffold gives the cover its bar: the title, the X on the
        // leading edge and nothing to confirm, like every view that only shows.
        HLSheetScaffold(
            verbatim: title,
            size: .cover,
            closeIdentifier: "chartDetail.fullscreen.dismiss"
        ) {
            VStack(spacing: HLSpace.sm) {
                StoredStateLine(text: age)
                    .padding(.horizontal, HLSpace.md)
                if hasCourse {
                    plot
                        .padding(.horizontal, HLSpace.md)
                        .padding(.bottom, HLLayout.cardInset)
                } else {
                    // The cover opens only on a drawn chart, so it is empty
                    // only after a change of period inside it: the title names
                    // the period, not a missing history.
                    HLEmptyState(icon: "chart.line.flattrend.xyaxis", title: "No measurements in the selected range")
                        .accessibilityIdentifier("chart.fullscreen.empty")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, HLSpace.sm)
            // The same floating period bar as the page it zoomed from, so the
            // two read as one control.
            .modifier(FullscreenChartPeriodBar(period: period))
        }
        // The one place the phone may turn: across, the chart takes the
        // whole width (the plot has only side padding and two date labels, so
        // the time axis widens instead of crowding). Leaving the cover turns
        // the app upright again.
        .onAppear { allowsLandscape(true) }
        .onDisappear { allowsLandscape(false) }
    }
}

extension FullscreenChartFrame where Period == HLTimeRange {
    /// The chart of a page with one fixed window: no period bar.
    init(title: String, hasCourse: Bool, @ViewBuilder plot: () -> Plot) {
        self.init(title: title, period: nil, hasCourse: hasCourse, plot: plot)
    }
}

/// The scene policy behind the frame. The scene asks for its orientations
/// only from iOS 27 on; before that the plist holds.
@MainActor
enum FullscreenChartOrientation {
    static func apply(_ allowed: Bool) {
        if #available(iOS 27.0, *) { OrientationPolicy.allowLandscape(allowed) }
    }
}

private struct FullscreenChartPeriodBar<Period: HLRangeOption>: ViewModifier where Period.AllCases: RandomAccessCollection {
    let period: Binding<Period>?

    func body(content: Content) -> some View {
        if let period {
            content.hlPeriodBar(selection: period, label: "Time range")
        } else {
            content
        }
    }
}

// MARK: - Opening it

extension View {
    /// Presents a chart cover that zooms out of the card marked as
    /// `sourceID` in `namespace`, and takes it away without the zoom the
    /// moment another tab is chosen.
    ///
    /// The cover zooms back into the chart card on dismiss. A deep link,
    /// notification or Quick Action that switches the tab while the cover is
    /// up takes that card out of the window; an animated zoom dismissal from
    /// a detached source aborts inside UIKit's morph
    /// (`_morphPreviewFromCurrentState`, the 286 crash). So no zoom ever runs
    /// against a vanished source.
    func fullscreenChartCover(
        isPresented: Binding<Bool>,
        from sourceID: String,
        in namespace: Namespace.ID,
        @ViewBuilder cover: @escaping () -> some View
    ) -> some View {
        modifier(FullscreenChartPresentation(isPresented: isPresented, sourceID: sourceID, namespace: namespace, cover: cover))
    }

    /// Lets a tap on a chart card, its plot included, open its chart on the
    /// whole screen, with the zoom out of the card. `isPresented` is the
    /// page's, whose bar opens the same cover (``HLTabHeaderAction/fullScreenChart(identifier:isPresented:)``).
    /// `isEnabled` is `false` while the card draws no chart; the cover, once
    /// open, stays through a change of period.
    func opensFullscreenChart(
        isPresented: Binding<Bool>,
        isEnabled: Bool,
        @ViewBuilder cover: @escaping () -> some View
    ) -> some View {
        modifier(FullscreenChartCardTap(isPresented: isPresented, isEnabled: isEnabled, cover: cover))
    }

    /// What a tap on the chart of a card does, wherever in the card it lands:
    /// on the plot, whose scrub would else keep it, and beside it.
    func fullscreenChartTap(isEnabled: Bool = true, _ open: @escaping @MainActor () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture {
                if isEnabled { open() }
            }
            .environment(\.hlChartTap, isEnabled ? HLChartTap(action: open) : nil)
    }

    /// What VoiceOver says about a chart that opens on the whole screen. On
    /// the chart and not on the card, so the lines beside it do not read as
    /// buttons. The double tap runs the card's own tap.
    func fullscreenChartTraits() -> some View {
        modifier(FullscreenChartTraits())
    }
}

extension HLTabHeaderAction {
    /// The page's course on the whole screen, from the bar.
    @MainActor
    static func fullScreenChart(identifier: String, isPresented: Binding<Bool>) -> HLTabHeaderAction {
        .fullScreen(label: "timeline.fullChart.open", identifier: identifier) { isPresented.wrappedValue = true }
    }
}

private struct FullscreenChartPresentation<Cover: View>: ViewModifier {
    @Binding var isPresented: Bool
    let sourceID: String
    let namespace: Namespace.ID
    let cover: () -> Cover
    /// Optional so previews and hosts without a router keep working.
    @Environment(AppRouter.self) private var router: AppRouter?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented) {
                cover()
                    .hlZoomTransition(from: sourceID, in: namespace)
            }
            .onChange(of: router?.selectedTab) { _, _ in
                guard isPresented else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { isPresented = false }
            }
    }
}

private struct FullscreenChartCardTap<Cover: View>: ViewModifier {
    @Binding var isPresented: Bool
    let isEnabled: Bool
    let cover: () -> Cover
    @Namespace private var zoom
    private static var sourceID: String {
        "chart.card.zoom"
    }

    func body(content: Content) -> some View {
        content
            .fullscreenChartTap(isEnabled: isEnabled) { isPresented = true }
            .matchedTransitionSource(id: AnyHashable(Self.sourceID), in: zoom)
            .fullscreenChartCover(isPresented: $isPresented, from: Self.sourceID, in: zoom, cover: cover)
    }
}

private struct FullscreenChartTraits: ViewModifier {
    @Environment(\.hlChartTap) private var tap

    func body(content: Content) -> some View {
        if let tap {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Double-tap to open the chart full screen"))
                .accessibilityAction { tap.action() }
        } else {
            content
        }
    }
}
