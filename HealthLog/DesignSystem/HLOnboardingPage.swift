import SwiftUI

/// The column every onboarding step stands in: at most
/// ``HLLayout/onboardingColumnWidth`` (540 pt, a form sheet) wide, centred
/// beyond it. The column is the step's whole width; the step keeps its own
/// margins inside it, so a step in a wide window looks as it looks on a
/// 540 pt screen, and on every iPhone and the Duo's outer screen exactly as
/// before.
public enum HLOnboardingColumn {
    /// The width of the column in a container `containerWidth` wide.
    public static func width(containerWidth: CGFloat) -> CGFloat {
        max(0, min(containerWidth, HLLayout.onboardingColumnWidth))
    }

    /// The room on each side of the column, zero up to the column width.
    public static func sideInset(containerWidth: CGFloat) -> CGFloat {
        max(0, (containerWidth - width(containerWidth: containerWidth)) / 2)
    }
}

/// The frame of an onboarding step: one scrolling column of form-sheet
/// width, and the step's actions pinned in the bottom bar of the same
/// column. Head and progress of the flow take ``SwiftUI/View/hlOnboardingColumn()``,
/// so head, content, progress and bar share one pair of edges.
///
/// The step brings its own content margins, as it did on the phone. The
/// page scrolls throughout, so no step can cut its actions off on a short
/// window (the Duo's outer screen) or at a large text size.
public struct HLOnboardingPage<Content: View, Bar: View>: View {
    private let content: Content
    private let bar: Bar?

    /// A step with its actions in the bottom bar.
    public init(@ViewBuilder content: () -> Content, @ViewBuilder bar: () -> Bar) {
        self.content = content()
        self.bar = bar()
    }

    public var body: some View {
        if let bar {
            scroll.hlBottomBar(columnWidth: HLLayout.onboardingColumnWidth) { bar }
        } else {
            scroll
        }
    }

    private var scroll: some View {
        ScrollView {
            content.hlOnboardingColumn()
        }
    }
}

public extension HLOnboardingPage where Bar == EmptyView {
    /// A step that keeps its actions in its content (the address and the
    /// sign-in step, whose button follows the field it confirms).
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
        bar = nil
    }
}

public extension View {
    /// Places the view in the onboarding column: up to
    /// ``HLLayout/onboardingColumnWidth`` wide, centred beyond it. For the
    /// flow's head and progress bar, which stand above the step's page.
    func hlOnboardingColumn() -> some View {
        frame(maxWidth: HLLayout.onboardingColumnWidth)
            .frame(maxWidth: .infinity)
    }

    /// The one title of an onboarding step: the large title, wrapping
    /// rather than cut, since a step's title is a short sentence that has to
    /// be read whole in every language and at every text size.
    func hlOnboardingTitle() -> some View {
        font(.hlLargeTitle)
            .foregroundStyle(HLText.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
