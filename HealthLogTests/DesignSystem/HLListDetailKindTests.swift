import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// `HLListDetail(kind:)`: a list of rows has its detail beside it from the
/// pair stage of its content on, 300 to 400 pt wide and never wider than the
/// detail; a table has it beside from 900 on, 400 to 600 pt wide.
@Suite("HLListDetailKind")
struct HLListDetailKindTests {
    /// The width list of the layout programme (plan 5.1) and where a list of
    /// rows stands beside its detail: from 648 (616 of content and a 16 pt
    /// margin on each side) on.
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 647, 648, 669, 680, 712, 744, 781, 802, 858, 899, 900, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    @Test("rows: beside the detail from the pair stage of the content on", arguments: widths)
    func rowsSideBySide(width: CGFloat) {
        let layout = HLListDetailLayout.resolve(width: width, typeSize: .large, kind: .rows)
        #expect(layout.isSideBySide == (width >= 648))
        if layout.isSideBySide {
            #expect(layout.listWidth >= HLListDetailLayout.rowsListMinimum)
            #expect(layout.listWidth <= HLListDetailLayout.rowsListMaximum)
            #expect(width - layout.listWidth >= layout.listWidth)
        } else {
            #expect(layout.listWidth == width)
        }
    }

    @Test("rows: the list's width at the plan's widths")
    func rowsListWidths() {
        let expected: [(CGFloat, CGFloat)] = [
            (669, 300), (744, 300), (802, 305), (858, 326), (951, 361), (1032, 392), (1376, 400)
        ]
        for (width, list) in expected {
            #expect(HLListDetailLayout.resolve(width: width, typeSize: .large, kind: .rows).listWidth == list)
        }
    }

    @Test("the phone keeps only the list", arguments: [CGFloat(320), 402, 440, 466, 540])
    func phoneUnchanged(width: CGFloat) {
        for kind in [HLListDetailKind.rows, .table] {
            let layout = HLListDetailLayout.resolve(width: width, typeSize: .large, kind: kind)
            #expect(!layout.isSideBySide)
            #expect(layout.listWidth == width)
        }
    }

    @Test("table: beside the detail from 900 on, 400 to 600 pt wide", arguments: widths)
    func tableSideBySide(width: CGFloat) {
        let layout = HLListDetailLayout.resolve(width: width, typeSize: .large, kind: .table)
        #expect(layout.isSideBySide == (width >= 900))
        if layout.isSideBySide {
            #expect(layout.listWidth >= HLListDetailLayout.listMinimum)
            #expect(layout.listWidth <= HLListDetailLayout.listMaximum)
            #expect(width - layout.listWidth >= HLLayout.module)
        } else {
            #expect(layout.listWidth == width)
        }
        // The rule without a kind is the table's.
        #expect(HLListDetailLayout.resolve(width: width, typeSize: .large) == layout)
    }

    @Test("table: the table's width at the plan's widths")
    func tableListWidths() {
        #expect(HLListDetailLayout.tableBesideMinimum == 900)
        let expected: [(CGFloat, CGFloat)] = [(900, 495), (1032, 568), (1133, 600), (1376, 600)]
        for (width, list) in expected {
            #expect(HLListDetailLayout.resolve(width: width, typeSize: .large, kind: .table).listWidth == list)
        }
    }

    @Test("rows: one column from AX3 on, nothing beside an empty detail")
    func rowsTextSizeAndDetail() {
        #expect(HLListDetailLayout.resolve(width: 1032, typeSize: .accessibility1, kind: .rows).isSideBySide)
        #expect(!HLListDetailLayout.resolve(width: 1032, typeSize: .accessibility3, kind: .rows).isSideBySide)
        let empty = HLListDetailLayout.resolve(width: 1032, typeSize: .large, detailAvailable: false, kind: .rows)
        #expect(!empty.isSideBySide)
        #expect(empty.listWidth == 1032)
        #expect(HLListDetailLayout.resolve(width: nil, typeSize: .large, kind: .rows).listWidth == 0)
    }

    @Test("navigation: the sidebar's width, beside the page where rows are", arguments: widths)
    func navigation(width: CGFloat) {
        let layout = HLListDetailLayout.resolve(width: width, typeSize: .large, kind: .navigation)
        #expect(layout.isSideBySide == (width >= 648))
        #expect(layout.listWidth == (width >= 648 ? 320 : width))
        // The page beside it never gets less than the list.
        if layout.isSideBySide { #expect(width - layout.listWidth >= layout.listWidth) }
    }
}

/// A table with its detail under it (labs on an iPad upright, #380).
@Suite("HLListDetail below")
struct HLListDetailBelowTests {
    private func placement(
        _ width: CGFloat,
        height: CGFloat?,
        typeSize: DynamicTypeSize = .large,
        detailAvailable: Bool = true,
        kind: HLListDetailKind = .table
    ) -> HLListDetailLayout.Placement {
        HLListDetailLayout.resolve(
            width: width,
            height: height,
            typeSize: typeSize,
            detailAvailable: detailAvailable,
            kind: kind
        ).placement
    }

    @Test("under the table from two modules on, beside it from 900", arguments: HLListDetailKindTests.widths)
    func placements(width: CGFloat) {
        let expected: HLListDetailLayout.Placement = width >= 900 ? .beside : width >= 648 ? .below : .pushed
        #expect(placement(width, height: 1000) == expected)
    }

    @Test("a low window, a large text size and an empty table keep the list alone")
    func alone() {
        #expect(placement(712, height: 600) == .pushed)
        #expect(placement(712, height: 616) == .below)
        #expect(placement(712, height: nil) == .pushed)
        #expect(placement(712, height: 1000, typeSize: .accessibility3) == .pushed)
        #expect(placement(712, height: 1000, detailAvailable: false) == .pushed)
        #expect(placement(712, height: 1000, kind: .rows) == .beside)
    }

    @Test("below, the table keeps the whole width and its columns")
    func columns() {
        let layout = HLListDetailLayout.resolve(width: 712, height: 1000, typeSize: .large, kind: .table)
        #expect(layout.listWidth == 712)
        #expect(layout.showsDetail)
        #expect(!layout.isSideBySide)
        #expect(LabsTableLayout.columns(layout, typeSize: .large) == LabsTableLayout.Column.allCases)
    }

    @Test("a short table over its detail takes only the room of its rows")
    func belowListHeight() {
        #expect(HLListDetailLayout.belowListHeight(page: 1000, content: nil) == 450)
        #expect(HLListDetailLayout.belowListHeight(page: 1000, content: 1200) == 450)
        #expect(HLListDetailLayout.belowListHeight(page: 1000, content: 279.4) == 280)
    }
}
