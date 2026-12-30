import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// The page width (readable or surface), the content width a page hands its
/// elements, the side inset `hlAlignedToPage()` takes, and the two module
/// grid column rules `.pair` and `.supporting` beside the unchanged
/// `.sideBySide`.
@MainActor
@Suite("HLPage width and module columns")
struct HLPageWidthTests {
    /// The width list of the layout programme (plan 5.1), as page widths.
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 669, 680, 712, 744, 781, 802, 858, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    @Test("readable: false is the surface width, readable: true the readable one")
    func readableAlias() {
        #expect(HLPageWidth(readable: true) == .readable)
        #expect(HLPageWidth(readable: false) == .surface)
        #expect(HLPageWidth.readable.maximumContentWidth == 720)
        #expect(HLPageWidth.surface.maximumContentWidth == 1248)
    }

    @Test("the content width is the page less its margins, at most the width's maximum", arguments: widths)
    func contentWidth(page: CGFloat) {
        let inner = page - 2 * HLLayout.pageMargin
        let readable = HLPage<EmptyView>.contentWidth(containerWidth: page, width: .readable)
        let surface = HLPage<EmptyView>.contentWidth(containerWidth: page, width: .surface)
        #expect(readable == min(inner, 720))
        #expect(surface == min(inner, 1248))
        // A readable page measures what the list margins measure.
        #expect(readable == HLPageMargins.contentWidth(width: page))
    }

    @Test("the side inset is the page margin, more where the content stands centred", arguments: widths)
    func sideInset(page: CGFloat) {
        for width in [HLPageWidth.readable, .surface] {
            let inset = HLPage<EmptyView>.sideInset(containerWidth: page, width: width)
            let content = HLPage<EmptyView>.contentWidth(containerWidth: page, width: width)
            #expect(inset >= HLLayout.pageMargin)
            #expect(abs(2 * inset + content - page) <= 0.001)
        }
        // The readable inset is the list margin, so a bar lines up with a list.
        #expect(HLPage<EmptyView>.sideInset(containerWidth: page, width: .readable) == HLPageMargins.side(width: page))
    }

    @Test("on the phone (440) both widths give the 16 pt margin and 408 pt of content")
    func phoneUnchanged() {
        for width in [HLPageWidth.readable, .surface] {
            #expect(HLPage<EmptyView>.sideInset(containerWidth: 440, width: width) == 16)
            #expect(HLPage<EmptyView>.contentWidth(containerWidth: 440, width: width) == 408)
        }
    }

    @Test("a surface page stands centred at four modules beyond 1280 pt")
    func surfaceCentred() {
        #expect(HLPage<EmptyView>.contentWidth(containerWidth: 1280, width: .surface) == 1248)
        #expect(HLPage<EmptyView>.sideInset(containerWidth: 1770, width: .surface) == 261)
    }

    @Test("pair and supporting stand side by side from two modules on", arguments: widths)
    func moduleColumns(content: CGFloat) {
        let beside = content >= HLLayout.pairMinimum
        for columns in [HLPageColumns.pair, .supporting] {
            #expect((columns.arrangement(width: content) == .sideBySide) == beside)
        }
        // The first rule keeps its border at 736.
        #expect((HLPageColumns.sideBySide.arrangement(width: content) == .sideBySide) == (content >= 736))
        #expect(HLPageColumns.single.arrangement(width: content) == .stacked)
    }

    @Test("pair keeps equal halves at every width", arguments: widths)
    func pairHalves(content: CGFloat) {
        let widths = HLPageColumns.pair.columnWidths(width: content)
        #expect(widths.leading == widths.trailing)
        #expect(widths.leading == HLPageColumns.columnWidth(width: content))
    }

    @Test("supporting: halves below four modules, two thirds and at most 400 pt from four on", arguments: widths)
    func supportingWidths(content: CGFloat) {
        let widths = HLPageColumns.supporting.columnWidths(width: content)
        #expect(abs(widths.leading + widths.trailing + HLLayout.cardGap - content) <= 0.001 || content < HLLayout.cardGap)
        if content >= HLLayout.quadMinimum {
            #expect(widths.trailing == min(400, (content - HLLayout.cardGap) / 3))
            #expect(widths.trailing <= HLPageColumns.supportingMaximumWidth)
            #expect(widths.leading > widths.trailing)
        } else {
            #expect(widths.leading == widths.trailing)
        }
        // The legacy rule and pair never take thirds.
        let legacy = HLPageColumns.sideBySide.columnWidths(width: content)
        #expect(legacy.leading == legacy.trailing)
    }

    @Test("from AX3 on pair and supporting stack; at AX1 supporting keeps halves")
    func accessibility() {
        #expect(HLPageColumns.pair.arrangement(width: 1344, dynamicTypeSize: .accessibility3) == .stacked)
        #expect(HLPageColumns.supporting.arrangement(width: 1344, dynamicTypeSize: .accessibility5) == .stacked)
        #expect(HLPageColumns.pair.arrangement(width: 1344, dynamicTypeSize: .accessibility1) == .sideBySide)
        let widths = HLPageColumns.supporting.columnWidths(width: 1344, dynamicTypeSize: .accessibility1)
        #expect(widths.leading == widths.trailing)
    }

    @Test("side by side the leading column reads first for every two-column rule")
    func readingOrder() {
        for columns in [HLPageColumns.pair, .supporting, .sideBySide] {
            #expect(columns.readingPriority(leading: true) == 1)
            #expect(columns.readingPriority(leading: false) == 0)
        }
    }
}
