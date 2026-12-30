import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// The onboarding column: a form sheet's width, centred beyond it, the
/// whole width up to it. Head, progress, content and bottom bar take the
/// same column, so the rule is checked once at the width list of the
/// layout programme (plan 5.1).
@MainActor
@Suite("Onboarding column")
struct HLOnboardingColumnTests {
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 669, 680, 712, 744, 781, 802, 858, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    @Test("the column is the form sheet width")
    func token() {
        #expect(HLLayout.onboardingColumnWidth == 540)
    }

    @Test("the column fills up to 540 pt and stands centred at 540 beyond it", arguments: widths)
    func column(window: CGFloat) {
        let width = HLOnboardingColumn.width(containerWidth: window)
        let inset = HLOnboardingColumn.sideInset(containerWidth: window)
        #expect(width == min(window, 540))
        #expect(width + 2 * inset == window)
        if window <= 540 {
            // Every iPhone, the Duo's outer screen and a form sheet: the
            // step keeps the whole width and its own margins, as before.
            #expect(inset == 0)
        } else {
            #expect(width == 540)
        }
    }

    @Test("a step in the column never holds two columns", arguments: widths)
    func oneColumn(window: CGFloat) {
        let column = HLOnboardingColumn.width(containerWidth: window)
        let content = column - 2 * HLLayout.pageMargin
        #expect(HLLayout.stage(width: content) == .single)
        #expect(HLPageColumns.pair.arrangement(width: content) == .stacked)
    }

    @Test("a setup screen's content edges match a readable page up to the column width", arguments: widths)
    func setupEdges(window: CGFloat) {
        let column = HLOnboardingColumn.width(containerWidth: window)
        let inset = HLOnboardingColumn.sideInset(containerWidth: window)
        // The setup screen pads its stack with the page insets inside the column.
        let leading = inset + HLLayout.pageInsets.leading
        let content = column - HLLayout.pageInsets.leading - HLLayout.pageInsets.trailing
        if window <= 540 {
            // What the screen had on `HLPage` before: unchanged up to 540.
            #expect(leading == HLPage<EmptyView>.sideInset(containerWidth: window, width: .readable))
            #expect(content == HLPage<EmptyView>.contentWidth(containerWidth: window, width: .readable))
        } else {
            #expect(content == 540 - 2 * HLLayout.pageMargin)
            #expect(leading == (window - 540) / 2 + HLLayout.pageMargin)
        }
    }

    @Test("an empty or unmeasured container gives an empty column")
    func degenerate() {
        #expect(HLOnboardingColumn.width(containerWidth: 0) == 0)
        #expect(HLOnboardingColumn.sideInset(containerWidth: 0) == 0)
        #expect(HLOnboardingColumn.width(containerWidth: -10) == 0)
    }
}
