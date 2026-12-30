import SwiftUI

/// What a tile in a grid is. Each role has one minimum width and one most
/// columns, on every screen, so the same tile has the same size on Today,
/// Insights and a detail page. The columns come from ``HLAdaptiveGrid``.
public enum HLTileRole: Equatable, Sendable {
    /// A metric tile in its narrow row form (value, sparkline): the server's
    /// rule for Home's one row (#203), at most six as on the web.
    case metric
    /// A score ring with its value and name.
    case ring
    /// A card of text: a medication, a correlation, a vital value.
    case text
    /// A card with a chart and its axis, Today's grid of metric charts
    /// among them.
    case history

    /// The narrowest a tile of the role gets.
    public var minimumWidth: CGFloat {
        switch self {
        case .metric: 176
        case .ring: 128
        case .text, .history: HLLayout.module
        }
    }

    /// The most tiles of the role in one row.
    public var maximumColumns: Int {
        switch self {
        case .metric: 6
        case .ring: 5
        case .text, .history: 3
        }
    }

    /// The widest a tile of the role grows; `nil` where the row fills its
    /// width, so its edges line up with the cards above and below it.
    public var maximumTileWidth: CGFloat? {
        switch self {
        case .ring: HLLayout.tileMaxWidth
        case .metric, .text, .history: nil
        }
    }
}

/// The one grid of tiles in the app. Its column count comes from the width
/// it is given and the count of its tiles.
///
/// The rule (``columns(width:count:minimum:maximum:spacing:even:sharesRow:avoidsLoneTile:)``):
/// - As many columns as tiles of `minimumTileWidth` fit, at most
///   `maximumColumns`; `evenColumns` keeps the count even where the grid
///   spans the whole window of an open Duo without a sidebar, so no tile
///   lies across the fold.
/// - Fewer tiles than columns share the row where the row fills its width
///   (no `maximumTileWidth`); capped tiles keep their column and the short
///   row stands centred.
/// - A tile left alone in the last row: every tile in one row where the
///   width holds them all, else at most one column fewer where that leaves
///   none alone. Otherwise the last row stays leading.
/// - A tile never stretches across a row, and never grows over
///   `maximumTileWidth`. A single column fills the width it is given, like
///   every card beside it.
///
/// Every tile of a row is as tall as the tallest. It decides in the layout
/// pass from the width it is offered: nothing is stored, nothing jumps after
/// the first frame, and it measures its own container, never the window.
public struct HLAdaptiveGrid: Layout {
    /// The smallest a ring tile (ring, value, name) may get: the phone's two
    /// columns at every width down to a 320 pt window (136 pt each there),
    /// and five scores in one row from the iPad mini on (712 pt of content
    /// with the 16 pt tile gap). With even columns the folded Duo stays at two.
    public static let ringTileMinimumWidth: CGFloat = HLTileRole.ring.minimumWidth

    /// From this width on an odd count may stand in one row although the
    /// grid asks for even columns: wider than the open Duo's page (637 pt), so
    /// no fold runs through the row's middle tile. Hausregel.
    public static let oddRowMinimumWidth: CGFloat = 700

    public let minimumTileWidth: CGFloat
    public let maximumColumns: Int
    public let evenColumns: Bool
    public let maximumTileWidth: CGFloat?
    public let spacing: CGFloat
    /// Whether the count is chosen so no tile stands alone in the last row.
    public let avoidsLoneTile: Bool

    public init(
        minimumTileWidth: CGFloat,
        maximumColumns: Int,
        evenColumns: Bool = false,
        maximumTileWidth: CGFloat? = HLLayout.tileMaxWidth,
        spacing: CGFloat = HLLayout.tileGap,
        avoidsLoneTile: Bool = false
    ) {
        self.minimumTileWidth = minimumTileWidth
        self.maximumColumns = maximumColumns
        self.evenColumns = evenColumns
        self.maximumTileWidth = maximumTileWidth
        self.spacing = spacing
        self.avoidsLoneTile = avoidsLoneTile
    }

    /// The grid of a role: its minimum, its most columns (fewer at the
    /// accessibility sizes) and its cap; the last row closed where one
    /// column fewer closes it.
    public init(
        role: HLTileRole,
        dynamicTypeSize: DynamicTypeSize = .large,
        maximumColumns: Int? = nil,
        evenColumns: Bool = false,
        spacing: CGFloat = HLLayout.tileGap
    ) {
        self.init(
            minimumTileWidth: role.minimumWidth,
            maximumColumns: Self.maximumColumns(maximumColumns ?? role.maximumColumns, at: dynamicTypeSize),
            evenColumns: evenColumns,
            maximumTileWidth: role.maximumTileWidth,
            spacing: spacing,
            avoidsLoneTile: true
        )
    }

    // MARK: - Pure layout functions

    /// The number of columns at `width`: `min(maximum, floor(width / minimum))`,
    /// never under one. With a `spacing` the gaps count too, so no tile falls
    /// under `minimum`. With `even` an odd count above one drops by one.
    public static func columns(
        width: CGFloat,
        minimum: CGFloat,
        maximum: Int,
        spacing: CGFloat = 0,
        even: Bool = false
    ) -> Int {
        guard maximum > 1, minimum > 0, width.isFinite, width > 0 else { return 1 }
        let fitting = Int(((width + spacing) / (minimum + spacing)).rounded(.down))
        let count = max(1, min(maximum, fitting))
        if even, count > 1, !count.isMultiple(of: 2) { return count - 1 }
        return count
    }

    /// The number of columns for `count` tiles at `width`, the grid's whole
    /// rule (see the type). `sharesRow`: fewer tiles than columns take the
    /// row between them. `avoidsLoneTile`: a tile alone in the last row
    /// moves into one row where all fit; a lone tile or a last row two places
    /// short or more makes the grid take one column fewer where that leaves
    /// fewer empty places and none alone; an even grid never drops to an odd
    /// count under ``oddRowMinimumWidth``.
    public static func columns(
        width: CGFloat,
        count: Int,
        minimum: CGFloat,
        maximum: Int,
        spacing: CGFloat = HLLayout.tileGap,
        even: Bool = false,
        sharesRow: Bool = false,
        avoidsLoneTile: Bool = false
    ) -> Int {
        let base = columns(width: width, minimum: minimum, maximum: maximum, spacing: spacing, even: even)
        guard count > 0, base > 1 else { return base }
        if sharesRow, count < base { return count }
        guard avoidsLoneTile else { return base }
        return closingColumns(
            base: base,
            count: count,
            fitting: columns(width: width, minimum: minimum, maximum: maximum, spacing: spacing),
            oddAllowed: !even || width >= oddRowMinimumWidth
        )
    }

    /// The columns that close the last row of `count` tiles in `base`
    /// columns (the rule of ``columns(width:count:minimum:maximum:spacing:even:sharesRow:avoidsLoneTile:)``
    /// without the width): a lone tile moves into one row where `fitting`
    /// columns hold every tile; a lone tile or two empty places and more
    /// take one column fewer where that leaves fewer empty places and none
    /// alone. `oddAllowed: false` never lands on an odd count above one.
    public static func closingColumns(base: Int, count: Int, fitting: Int, oddAllowed: Bool = true) -> Int {
        guard base > 1, leavesGap(itemCount: count, columns: base) else { return base }
        if leavesLoneTile(itemCount: count, columns: base),
           count <= fitting, count.isMultiple(of: 2) || oddAllowed
        {
            return count
        }
        let fewer = base - 1
        if fewer >= 2, fewer.isMultiple(of: 2) || oddAllowed,
           !leavesLoneTile(itemCount: count, columns: fewer),
           emptyPlaces(itemCount: count, columns: fewer) < emptyPlaces(itemCount: count, columns: base)
        {
            return fewer
        }
        return base
    }

    /// Whether `itemCount` tiles in `columns` columns leave one tile alone in
    /// the last row.
    public static func leavesLoneTile(itemCount: Int, columns: Int) -> Bool {
        columns > 1 && itemCount > columns && itemCount % columns == 1
    }

    /// The empty places of the last row: none where the tiles fill every
    /// row or stand in one row.
    public static func emptyPlaces(itemCount: Int, columns: Int) -> Int {
        guard columns > 1, itemCount > columns else { return 0 }
        return (columns - itemCount % columns) % columns
    }

    /// Whether the last row is open enough for the grid to try one column
    /// fewer: a tile alone in it, or two places or more left empty (five and
    /// three become four and four, Today on the 13-inch iPad). A single
    /// empty place stays: one column fewer would make the page taller for
    /// one tile.
    public static func leavesGap(itemCount: Int, columns: Int) -> Bool {
        leavesLoneTile(itemCount: itemCount, columns: columns) || emptyPlaces(itemCount: itemCount, columns: columns) >= 2
    }

    /// The most columns a grid may use at a text size: `maximum` at the
    /// standard sizes, two from the first accessibility size on, one from
    /// AX3 on, so a value and its unit never shrink into an ellipsis.
    public static func maximumColumns(_ maximum: Int, at size: DynamicTypeSize) -> Int {
        if size >= .accessibility3 { return min(maximum, 1) }
        if size.isAccessibilitySize { return min(maximum, 2) }
        return maximum
    }

    /// The width of one tile in `columns` columns at `width`: the whole
    /// width in one column, the even share of the row otherwise, capped at
    /// `maximum` where a cap is set.
    public static func tileWidth(
        width: CGFloat,
        columns: Int,
        spacing: CGFloat = HLLayout.tileGap,
        maximum: CGFloat? = HLLayout.tileMaxWidth
    ) -> CGFloat {
        guard columns > 1 else { return max(0, width) }
        let share = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        return max(0, min(maximum ?? share, share))
    }

    /// How wide the row of `columns` tiles stands at `width`.
    public static func rowWidth(
        width: CGFloat,
        columns: Int,
        spacing: CGFloat = HLLayout.tileGap,
        maximum: CGFloat? = HLLayout.tileMaxWidth
    ) -> CGFloat {
        let count = CGFloat(max(1, columns))
        return tileWidth(width: width, columns: columns, spacing: spacing, maximum: maximum) * count
            + spacing * (count - 1)
    }

    // MARK: - This grid's answers

    /// The number of columns at `width` before the count of tiles is known.
    public func columns(width: CGFloat) -> Int {
        Self.columns(width: width, minimum: minimumTileWidth, maximum: maximumColumns, spacing: spacing, even: evenColumns)
    }

    /// The number of columns for `itemCount` tiles at `width`.
    public func columns(width: CGFloat, itemCount: Int) -> Int {
        Self.columns(
            width: width,
            count: itemCount,
            minimum: minimumTileWidth,
            maximum: maximumColumns,
            spacing: spacing,
            even: evenColumns,
            sharesRow: maximumTileWidth == nil,
            avoidsLoneTile: avoidsLoneTile
        )
    }

    /// The width of one tile at `width` in the count of ``columns(width:)``.
    public func tileWidth(width: CGFloat) -> CGFloat {
        tileWidth(width: width, count: columns(width: width))
    }

    /// The width of one tile at `width` in `count` columns.
    public func tileWidth(width: CGFloat, count: Int) -> CGFloat {
        Self.tileWidth(width: width, columns: count, spacing: spacing, maximum: maximumTileWidth)
    }

    /// How wide the row stands at `width`; the rest is shared on both sides.
    public func rowWidth(width: CGFloat) -> CGFloat {
        rowWidth(width: width, count: columns(width: width))
    }

    /// How wide a row of `count` columns stands at `width`.
    public func rowWidth(width: CGFloat, count: Int) -> CGFloat {
        Self.rowWidth(width: width, columns: count, spacing: spacing, maximum: maximumTileWidth)
    }

    // MARK: - Layout

    public struct Cache {
        var width: CGFloat = -1
        var rowHeights: [CGFloat] = []
    }

    public func makeCache(subviews _: Subviews) -> Cache {
        Cache()
    }

    public func updateCache(_ cache: inout Cache, subviews _: Subviews) {
        cache = Cache()
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? idealWidth
        measure(width: width, subviews: subviews, cache: &cache)
        let rows = CGFloat(cache.rowHeights.count)
        return CGSize(width: width, height: cache.rowHeights.reduce(0, +) + spacing * max(0, rows - 1))
    }

    public func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        measure(width: bounds.width, subviews: subviews, cache: &cache)
        let count = columns(width: bounds.width, itemCount: subviews.count)
        let tile = tileWidth(width: bounds.width, count: count)
        // A capped row stands centred; a short single row of capped tiles
        // too, at the width of the tiles it holds.
        let used = min(count, max(1, subviews.count))
        let row = rowWidth(width: bounds.width, count: count) - CGFloat(count - used) * (tile + spacing)
        let leading = bounds.minX + max(0, (bounds.width - row) / 2)
        var y = bounds.minY
        for (rowIndex, height) in cache.rowHeights.enumerated() {
            for column in 0 ..< count where rowIndex * count + column < subviews.count {
                // One column: the tile's own height; a row: the tallest one's.
                let proposed = count > 1 ? height : nil
                subviews[rowIndex * count + column].place(
                    at: CGPoint(x: leading + CGFloat(column) * (tile + spacing), y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: tile, height: proposed)
                )
            }
            y += height + spacing
        }
    }

    private func measure(width: CGFloat, subviews: Subviews, cache: inout Cache) {
        guard cache.width != width else { return }
        let count = columns(width: width, itemCount: subviews.count)
        let proposal = ProposedViewSize(width: tileWidth(width: width, count: count), height: nil)
        cache.width = width
        cache.rowHeights = stride(from: 0, to: subviews.count, by: count).map { first in
            subviews[first ..< min(first + count, subviews.count)]
                .map { $0.sizeThatFits(proposal).height }
                .max() ?? 0
        }
    }

    /// Without a proposed width the grid asks for its maximum columns of
    /// minimum tiles.
    private var idealWidth: CGFloat {
        let count = CGFloat(max(1, maximumColumns))
        return minimumTileWidth * count + spacing * (count - 1)
    }
}

#Preview("HLAdaptiveGrid") {
    ScrollView {
        HLAdaptiveGrid(minimumTileWidth: 160, maximumColumns: 3) {
            ForEach(0 ..< 7, id: \.self) { index in
                HLCard {
                    Text(verbatim: "Tile \(index + 1)")
                        .font(.hlBody)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
            }
        }
        .padding(HLLayout.pageInsets)
    }
    .background(HLSurface.primary)
}
