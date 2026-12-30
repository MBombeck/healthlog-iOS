import CoreGraphics
@testable import HealthLog
import SwiftUI
import Testing

/// The one grid's column rule for a count of tiles (plan 1.4): few tiles
/// share the row, a lone last tile moves into one row or the grid takes at
/// most one column fewer, otherwise the last row stays leading; no tile ever
/// stretches across a row. Checked at the programme's width list.
@MainActor
@Suite("HLAdaptiveGrid column rule")
struct HLAdaptiveGridRuleTests {
    nonisolated static let widths: [CGFloat] = [
        320, 440, 466, 540, 600, 615, 616, 637, 669, 680, 712, 744, 781, 802, 858, 919,
        931, 932, 951, 967, 968, 1024, 1032, 1133, 1247, 1248, 1344, 1376, 1770
    ]

    nonisolated static let roles: [HLTileRole] = [.metric, .ring, .text, .history]

    @Test("the roles: one minimum and one most columns each")
    func roles() {
        #expect(HLTileRole.metric.minimumWidth == 176)
        #expect(HLTileRole.metric.maximumColumns == 6)
        #expect(HLTileRole.ring.minimumWidth == HLAdaptiveGrid.ringTileMinimumWidth)
        #expect(HLTileRole.ring.maximumTileWidth == HLLayout.tileMaxWidth)
        #expect(HLTileRole.text.minimumWidth == HLLayout.module)
        #expect(HLTileRole.history.minimumWidth == HLLayout.module)
        #expect(HLTileRole.text.maximumColumns == 3)
        #expect(HLTileRole.metric.maximumTileWidth == nil)
        #expect(DashboardTileRow.ruleTileWidth == HLTileRole.metric.minimumWidth)
        #expect(DashboardTileRow.ruleMaximumColumns == HLTileRole.metric.maximumColumns)
    }

    @Test("at every width and count the rule holds its promises", arguments: widths)
    func promises(width: CGFloat) {
        for role in Self.roles {
            for even in [false, true] {
                let grid = HLAdaptiveGrid(role: role, evenColumns: even)
                let base = grid.columns(width: width)
                for count in 1 ... 13 {
                    let columns = grid.columns(width: width, itemCount: count)
                    #expect(columns >= 1)
                    // More than the even count only to put every tile in one row.
                    #expect(columns <= base || (even && columns == count))
                    #expect(columns <= role.maximumColumns)
                    // Never a tile narrower than the role allows.
                    if columns > 1 {
                        #expect(grid.tileWidth(width: width, count: columns) >= role.minimumWidth - 0.001)
                    }
                    // Fewer columns than the width holds only to share a row,
                    // to put every tile in one row, or one fewer to close it.
                    if columns < base {
                        #expect(columns == count || columns == base - 1)
                    }
                    // An even grid stays even under the odd-row width.
                    if even, width < HLAdaptiveGrid.oddRowMinimumWidth, columns > 1 {
                        #expect(columns.isMultiple(of: 2))
                    }
                }
            }
        }
    }

    @Test("few tiles share a filled row; capped tiles keep their columns")
    func fewTiles() {
        let metric = HLAdaptiveGrid(role: .metric)
        #expect(metric.columns(width: 1024, itemCount: 2) == 2)
        #expect(metric.columns(width: 1024, itemCount: 1) == 1)
        let ring = HLAdaptiveGrid(minimumTileWidth: 128, maximumColumns: 4, evenColumns: true, avoidsLoneTile: true)
        #expect(ring.columns(width: 720, itemCount: 3) == 4)
        #expect(ring.columns(width: 720, itemCount: 3) == ring.columns(width: 720))
    }

    @Test("a lone last tile: one row where all fit, else one column fewer where that closes it")
    func loneTile() {
        let today = HLAdaptiveGrid(minimumTileWidth: 236, maximumColumns: 4, maximumTileWidth: nil, avoidsLoneTile: true)
        // Five in four would leave one alone; three per row leaves two.
        #expect(today.columns(width: 1000, itemCount: 5) == 3)
        // Nine in four leave one; nine in three close every row.
        #expect(today.columns(width: 1000, itemCount: 9) == 3)
        // Thirteen leave one alone in four and in three: the last row stays leading.
        #expect(today.columns(width: 1000, itemCount: 13) == 4)
        // Never two columns fewer: six columns, thirteen tiles (6+6+1, 5+5+3).
        let six = HLAdaptiveGrid(minimumTileWidth: 100, maximumColumns: 6, maximumTileWidth: nil, avoidsLoneTile: true)
        #expect(six.columns(width: 700, itemCount: 13) == 5)
        #expect(six.columns(width: 700, itemCount: 7) == 5, "six leave one, five leave two")
        // Thirty-one leave one alone in six and in five; four would close it,
        // but that is two fewer, so the last row stays leading.
        #expect(six.columns(width: 700, itemCount: 31) == 6)
        // Without the option the count stays.
        let plain = HLAdaptiveGrid(minimumTileWidth: 236, maximumColumns: 4, maximumTileWidth: nil)
        #expect(plain.columns(width: 1000, itemCount: 5) == 4)
    }

    @Test("a last row two places short or more: one column fewer where that fills it more and leaves none alone")
    func closingGaps() {
        // Five over three on the 13-inch iPad becomes four over four.
        #expect(HLAdaptiveGrid.closingColumns(base: 5, count: 8, fitting: 5) == 4)
        // Five over two becomes four over three.
        #expect(HLAdaptiveGrid.closingColumns(base: 5, count: 7, fitting: 5) == 4)
        // Four over two becomes three over three, but not where odd is barred.
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 6, fitting: 4) == 3)
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 6, fitting: 4, oddAllowed: false) == 4)
        // One empty place stays: three over two, four over three.
        #expect(HLAdaptiveGrid.closingColumns(base: 3, count: 5, fitting: 3) == 3)
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 7, fitting: 4) == 4)
        // Four over four over two: three would leave one alone.
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 10, fitting: 4) == 4)
        // Filled rows and a single row stay.
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 8, fitting: 4) == 4)
        #expect(HLAdaptiveGrid.closingColumns(base: 4, count: 3, fitting: 4) == 4)
        // Two columns never drop to one.
        #expect(HLAdaptiveGrid.closingColumns(base: 2, count: 3, fitting: 2) == 2)
        #expect(HLAdaptiveGrid.emptyPlaces(itemCount: 8, columns: 5) == 2)
        #expect(HLAdaptiveGrid.emptyPlaces(itemCount: 3, columns: 5) == 0)
        #expect(HLAdaptiveGrid.leavesGap(itemCount: 7, columns: 4) == false)
        #expect(HLAdaptiveGrid.leavesGap(itemCount: 6, columns: 4))
    }

    @Test("the closing rule at the width list: never two columns fewer, never a tile alone where one fewer avoids it", arguments: widths)
    func closingAtWidths(width: CGFloat) {
        let grid = HLAdaptiveGrid(role: .metric)
        let base = grid.columns(width: width)
        for count in (base + 1) ... (base * 3 + 1) {
            let columns = grid.columns(width: width, itemCount: count)
            #expect(columns == base || columns == base - 1)
            if columns == base - 1 {
                #expect(HLAdaptiveGrid.emptyPlaces(itemCount: count, columns: columns)
                    < HLAdaptiveGrid.emptyPlaces(itemCount: count, columns: base))
                #expect(!HLAdaptiveGrid.leavesLoneTile(itemCount: count, columns: columns))
            }
        }
    }

    @Test("an even grid keeps even columns over the open Duo's fold, odd rows only from 700 pt")
    func evenGrid() {
        let ring = HLAdaptiveGrid(minimumTileWidth: 128, maximumColumns: 5, evenColumns: true, avoidsLoneTile: true)
        // The open Duo (637): five do not fit, three would cross the fold.
        #expect(ring.columns(width: 637, itemCount: 5) == 4)
        // The iPad mini page (712): all five in one row.
        #expect(ring.columns(width: 712, itemCount: 5) == 5)
        // The phone: two columns, the fifth tile leading in its own row.
        #expect(ring.columns(width: 370, itemCount: 5) == 2)
    }

    @Test("on the phone (440) every grid of the app keeps its columns")
    func phoneUnchanged() {
        let content: CGFloat = 408
        #expect(TodayLayout.tileGrid.columns(width: content, itemCount: 7) == 1)
        #expect(TodayLayout.tileGrid.tileWidth(width: content) == content)
        #expect(TodayMorningPresentation.grid(.large).columns(width: content, itemCount: 3) == 1)
        let ring = HLAdaptiveGrid(minimumTileWidth: 128, maximumColumns: 5, evenColumns: true, avoidsLoneTile: true)
        for count in 2 ... 7 {
            #expect(ring.columns(width: content, itemCount: count) == 2)
        }
        #expect(ring.tileWidth(width: content, count: 2) == 196)
        #expect(DashboardTileRow.rowGrid(columns: 2).columns(width: content, itemCount: 2) == 2)
    }

    @Test("the role grid caps its columns at the accessibility sizes")
    func roleAccessibility() {
        #expect(HLAdaptiveGrid(role: .metric, dynamicTypeSize: .accessibility1).maximumColumns == 2)
        #expect(HLAdaptiveGrid(role: .metric, dynamicTypeSize: .accessibility3).maximumColumns == 1)
        #expect(HLAdaptiveGrid(role: .text, maximumColumns: 2).maximumColumns == 2)
    }
}
