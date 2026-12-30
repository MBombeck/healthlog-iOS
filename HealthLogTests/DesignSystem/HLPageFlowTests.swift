import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// ``HLPageFlow``: one column in the given order on a phone, two columns from
/// two modules on, never a column beside a hole (#348).
@Suite("HLPageFlow")
struct HLPageFlowTests {
    private typealias Block = HLPageFlowLayout.Block

    private nonisolated static let blocks = [
        HLPageFlowLayout.Block(side: .leading, height: 100),
        HLPageFlowLayout.Block(side: .trailing, height: 40),
        HLPageFlowLayout.Block(side: .leading, height: 0),
        HLPageFlowLayout.Block(side: .trailing, height: 60),
        HLPageFlowLayout.Block(side: .leading, height: 30)
    ]

    @Test("stacked: the given order, a card gap between two, nothing for an empty block")
    func stacked() {
        let placed = HLPageFlowLayout.positions(blocks: Self.blocks, isPair: false)
        #expect(placed.tops == [0, 116, 172, 172, 248])
        #expect(placed.height == 278)
    }

    @Test("side by side: each column keeps its own order and starts at the top")
    func sideBySide() {
        let placed = HLPageFlowLayout.positions(blocks: Self.blocks, isPair: true)
        #expect(placed.tops == [0, 0, 116, 56, 116])
        #expect(placed.height == 146)
    }

    @Test("two columns from two modules on", arguments: HLListDetailKindTests.widths)
    func pairFromTwoModules(width: CGFloat) {
        #expect(HLPageFlowLayout.isPair(blocks: Self.blocks, width: width) == (width >= 616))
        #expect(!HLPageFlowLayout.isPair(blocks: Self.blocks, width: width, dynamicTypeSize: .accessibility3))
    }

    @Test("an empty column leaves the blocks in one")
    func emptyColumn() {
        let onlyLeading = [Block(side: .leading, height: 100), Block(side: .trailing, height: 0)]
        #expect(!HLPageFlowLayout.isPair(blocks: onlyLeading, width: 1000))
        #expect(!HLPageFlowLayout.isPair(blocks: [], width: 1000))
    }

    @Test("a heading alone beside a full column is a hole too")
    func nearlyEmptyColumn() {
        let heading = [Block(side: .leading, height: 60), Block(side: .trailing, height: 320)]
        #expect(!HLPageFlowLayout.isPair(blocks: heading, width: 1000))
        let card = [Block(side: .leading, height: 80), Block(side: .trailing, height: 320)]
        #expect(HLPageFlowLayout.isPair(blocks: card, width: 1000))
    }
}

/// The two columns of the Insights overview and the order editor over them.
@Suite("Insights overview columns")
struct InsightsOverviewColumnsTests {
    @Test("text left, values right")
    func sides() {
        for id in [
            InsightsLayoutSectionId.wellnessScores, InsightsLayoutSectionId.dailyBriefing,
            InsightsLayoutSectionId.signals, InsightsLayoutSectionId.rhythmEvents, InsightsLayoutSectionId.healthStatus
        ] {
            #expect(InsightsOverviewColumns.side(of: id) == .leading)
        }
        for id in [
            InsightsLayoutSectionId.vitals, InsightsLayoutSectionId.cycleSummary,
            InsightsLayoutSectionId.breathing, InsightsLayoutSectionId.labsChanges
        ] {
            #expect(InsightsOverviewColumns.side(of: id) == .trailing)
        }
    }

    @Test("arranging one column keeps the other column's slots")
    func reordering() {
        let ids = ["daily-briefing", "vitals", "signals", "breathing"]
        let right = InsightsOverviewColumns.reordering(ids, side: .trailing, to: ["breathing", "vitals"])
        #expect(right == ["daily-briefing", "breathing", "signals", "vitals"])
        let left = InsightsOverviewColumns.reordering(right, side: .leading, to: ["signals", "daily-briefing"])
        #expect(left == ["signals", "breathing", "daily-briefing", "vitals"])
    }

    @Test("the strip runs over the column of the page under it")
    func stripWidth() {
        #expect(InsightsStripLayout.width(pageWidth: 440, page: .surface) == 440)
        #expect(InsightsStripLayout.width(pageWidth: 1056, page: .surface) == 1056)
        #expect(InsightsStripLayout.width(pageWidth: 1770, page: .surface) == HLLayout.surfaceMaxWidth + 2 * HLLayout.pageMargin)
        #expect(InsightsStripLayout.width(pageWidth: 1056) == HLLayout.readableWidth + 2 * HLLayout.pageMargin)
    }
}
