import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// The module grid: 300 pt modules with the 16 pt card gap, every threshold
/// derived from them, and the stage as a pure function of the width an
/// element is given.
@Suite("HLLayout module grid")
struct HLLayoutStageTests {
    /// The width list of the layout programme (plan 5.1), the stage borders
    /// 615/616, 931/932, 967/968 and 1247/1248 included.
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 669, 680, 712, 744, 781, 802, 858, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    nonisolated static let stages: [HLLayoutStage] = [
        .single, .single, .single, .single, .single, .single, .pair, .pair, .pair, .pair, .pair, .pair,
        .pair, .pair, .pair, .pair, .pair, .triple, .triple, .triple, .triple, .triple, .triple, .triple,
        .triple, .quad, .quad, .quad, .quad
    ]

    @Test("the stage at every width of the list", arguments: zip(widths, stages))
    func stagePerWidth(width: CGFloat, expected: HLLayoutStage) {
        #expect(HLLayout.stage(width: width) == expected)
        #expect(HLLayout.stage(width: width, dynamicTypeSize: .large) == expected)
        // The rule as the plan writes it.
        let formula = min(4, max(1, Int(((width + 16) / 316).rounded(.down))))
        #expect(HLLayout.stage(width: width).modules == formula)
        #expect(width >= HLLayout.stage(width: width).minimumWidth)
    }

    @Test("a card's action is at most 320 wide from two modules on, and unlimited on the phone", arguments: widths)
    func actionWidthPerPage(width: CGFloat) {
        let limit = HLLayout.actionWidthLimit(pageContentWidth: width)
        #expect(limit == (width >= 616 ? 320 : nil))
    }

    @Test("an unmeasured page and the largest type keep the whole width")
    func actionWidthUnlimited() {
        #expect(HLLayout.actionWidthLimit(pageContentWidth: nil) == nil)
        #expect(HLLayout.actionWidthLimit(pageContentWidth: 1024, dynamicTypeSize: .accessibility3) == nil)
        #expect(HLLayout.actionWidthLimit(pageContentWidth: 1024, dynamicTypeSize: .accessibility1) == 320)
    }

    @Test("the tokens derive from the module and the card gap")
    func tokens() {
        #expect(HLLayout.module == 300)
        #expect(HLLayout.cardGap == 16)
        #expect(HLLayout.paneGap == 32)
        #expect(HLLayout.pairMinimum == 616)
        #expect(HLLayout.tripleMinimum == 932)
        #expect(HLLayout.quadMinimum == 1248)
        #expect(HLLayout.surfaceMaxWidth == 1248)
        #expect(HLLayout.sidebarWidth == HLColumnWidth(minimum: 280, ideal: 320, maximum: 360))
        #expect(HLLayout.sidebarBesideMinimum == 968)
        #expect(HLLayout.todayTilesFirstMinimum == 736)
        #expect(HLLayoutStage.pair.minimumWidth == HLLayout.pairMinimum)
        #expect(HLLayoutStage.triple.minimumWidth == HLLayout.tripleMinimum)
        #expect(HLLayoutStage.quad.minimumWidth == HLLayout.quadMinimum)
        #expect(HLLayoutStage.single.minimumWidth == 0)
    }

    /// The open Duo across, 951 pt with the sidebar folded, has 919 pt of
    /// content: 13 pt under three modules, so its two columns meet at the
    /// fold. The window border of the sidebar lies 17 pt above it.
    @Test("the open Duo across stays two modules, the sidebar border lies above its window")
    func duoAcross() {
        #expect(HLLayout.stage(width: 951 - 2 * HLLayout.pageMargin) == .pair)
        #expect(HLLayout.tripleMinimum - 919 == 13)
        #expect(HLLayout.sidebarBesideMinimum - 951 == 17)
    }

    @Test("on the phone every width is one module, as before", arguments: [CGFloat(288), 370, 408, 434])
    func phone(content: CGFloat) {
        #expect(HLLayout.stage(width: content) == .single)
    }

    @Test(
        "from the first accessibility size at most two modules, from AX3 one",
        arguments: [
            (DynamicTypeSize.large, HLLayoutStage.quad), (.xxxLarge, .quad), (.accessibility1, .pair),
            (.accessibility2, .pair), (.accessibility3, .single), (.accessibility5, .single)
        ]
    )
    func accessibilityCap(size: DynamicTypeSize, widest: HLLayoutStage) {
        #expect(HLLayout.stage(width: 1770, dynamicTypeSize: size) == widest)
        // A narrow width is never raised by the cap.
        #expect(HLLayout.stage(width: 440, dynamicTypeSize: size) == .single)
        #expect(HLLayout.stage(width: 700, dynamicTypeSize: size) == min(.pair, widest))
    }

    @Test("an unmeasured or broken width is one module")
    func degenerate() {
        #expect(HLLayout.stage(width: 0) == .single)
        #expect(HLLayout.stage(width: -40) == .single)
        #expect(HLLayout.stage(width: .infinity) == .single)
        #expect(HLLayout.stage(width: .nan) == .single)
    }
}

/// #273: a hero figure leaves room under it in a low window.
@Suite("HLLayout — hero figure by window height (#273)")
struct HLLayoutHeroTests {
    @Test(
        "At most 320 under 700 points: the outer Duo, the small iPhone, a phone held across",
        arguments: [402, 667, 678, 699] as [CGFloat]
    )
    func lowWindows(height: CGFloat) {
        #expect(HLLayout.heroSide(windowHeight: height) == 320)
    }

    @Test("360 as before on every other window", arguments: [700, 812, 874, 951, 956, 1133, 1376] as [CGFloat])
    func highWindows(height: CGFloat) {
        #expect(HLLayout.heroSide(windowHeight: height) == 360)
    }

    @Test("Not measured yet it is the regular size, so a tall phone never jumps")
    func unmeasured() {
        #expect(HLLayout.heroSide(windowHeight: 0) == 360)
    }
}
