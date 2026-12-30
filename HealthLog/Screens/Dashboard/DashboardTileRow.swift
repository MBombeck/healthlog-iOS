import SwiftUI

/// Home's one row of tiles (server 1.50, HealthLog#1577), as pure functions.
///
/// Closed, the row is its own grid of equal columns (``rowGrid(columns:)``)
/// holding the server's count for the width the grid measured itself
/// (``capacity(width:dynamicTypeSize:)``, #203): two narrow tiles side by
/// side on the phone, never one alone, three from 700 pt (an even count on
/// the open Duo), then as many as fit, at most six as on the web. The rest opens in place under
/// "All values". Which tiles come first, the server decides (`tiles.order`):
/// pinned, then those with something to say, then the saved order. On Home D
/// the charts follow under the tiles (``Shape/rowAndCharts``).
///
/// Without `tiles.order` (server 1.49) and without plan D nothing here
/// applies and Home stays exactly as it was: every tile in the saved order,
/// no "All values".
enum DashboardTileRow {
    /// The server's rule (#203, `tiles.order` in `openapi.yaml`): tiles at
    /// least 176 wide with a 12 gap, so a column needs 188.
    static let ruleTileWidth: CGFloat = HLTileRole.metric.minimumWidth
    static let ruleGap: CGFloat = 12
    /// Never fewer than two in the row: on a phone two narrow tiles stand
    /// side by side, never one alone.
    static let ruleMinimumColumns = 2
    /// At most six, as the web's content column holds (`one-row.ts`: the
    /// seventh tile always waits for "All values").
    static let ruleMaximumColumns = HLTileRole.metric.maximumColumns

    /// The server's count for a strip `width` points wide:
    /// `max(2, floor((width + 12) / 188))`, at most six.
    static func serverColumns(width: CGFloat) -> Int {
        let fitting = Int(((width + ruleGap) / (ruleTileWidth + ruleGap)).rounded(.down))
        return min(ruleMaximumColumns, max(ruleMinimumColumns, fitting))
    }

    /// The number of tiles in the closed row at the grid's `width` and the
    /// text size: the server's count; at the accessibility sizes at most two,
    /// from AX3 one (``HLAdaptiveGrid/maximumColumns(_:at:)``), since a value
    /// at that size does not fit a third of a phone. Never under one.
    /// Unmeasured (`nil`, zero) is the server's minimum.
    ///
    /// Under ``HLAdaptiveGrid/oddRowMinimumWidth`` an odd count drops by one:
    /// the open Duo's page (637 pt) holds three by the server's rule, and the
    /// middle tile would lie on the fold (#332). The phone never reaches
    /// three, so it keeps its two.
    static func capacity(width: CGFloat?, dynamicTypeSize: DynamicTypeSize) -> Int {
        let measured = width.flatMap { $0 > 0 ? $0 : nil }
        var columns = measured.map(serverColumns(width:)) ?? ruleMinimumColumns
        if let measured, measured < HLAdaptiveGrid.oddRowMinimumWidth, columns > ruleMinimumColumns,
           !columns.isMultiple(of: 2)
        {
            columns -= 1
        }
        return max(1, min(columns, HLAdaptiveGrid.maximumColumns(ruleMaximumColumns, at: dynamicTypeSize)))
    }

    /// The columns of the closed row for `count` tiles: the capacity, or
    /// fewer when fewer tiles stand, so they share the width as on the web.
    static func rowColumns(capacity: Int, count: Int) -> Int {
        max(1, min(capacity, count))
    }

    /// The closed row's grid: `columns` equal columns that fill the width
    /// with the rule's gap (``ruleGap``), the number the column count is
    /// worked out with. Drawn with the app's wider tile gap (16), the tiles
    /// were narrower than the 176 the rule promises them at a width that
    /// just holds one more column (UI audit K7).
    static func rowGrid(columns: Int) -> HLAdaptiveGrid {
        HLAdaptiveGrid(
            minimumTileWidth: 1,
            maximumColumns: max(1, columns),
            maximumTileWidth: nil,
            spacing: ruleGap,
            avoidsLoneTile: true
        )
    }

    /// The tiles in the row's order. `items` arrive in the saved order with
    /// every hidden or empty tile already gone, so an id of `serverOrder`
    /// without an item simply has nothing to show and is skipped.
    ///
    /// - `serverOrder == nil` (an older server): `items` unchanged.
    /// - A tile pinned in the live layout (`pinnedIds`) goes first, so a pin
    ///   set on this device shows before the next snapshot confirms it.
    /// - Then the order of `tiles.order`; a tile it does not name yet (shown
    ///   after the snapshot was taken) and a tile without a widget id follow
    ///   in the saved order.
    static func ordered<Item>(
        _ items: [Item],
        widgetId: (Item) -> String?,
        serverOrder: [String]?,
        pinnedIds: Set<String> = []
    ) -> [Item] {
        guard let serverOrder else { return items }
        var rank: [String: Int] = [:]
        for (index, id) in serverOrder.enumerated() where rank[id] == nil {
            rank[id] = index
        }
        return items.enumerated()
            .sorted { lhs, rhs in
                key(widgetId(lhs.element), rank: rank, pinnedIds: pinnedIds, savedIndex: lhs.offset)
                    < key(widgetId(rhs.element), rank: rank, pinnedIds: pinnedIds, savedIndex: rhs.offset)
            }
            .map(\.element)
    }

    /// Whether the tile menu offers "Always in the row" for a grid of
    /// `shape`: only the row of server 1.50. From server 1.51
    /// (`dashboard.saved-tile-order`) the pin is gone; the switch would
    /// spring back on every tap (bughunt #15).
    static func offersRowPin(shape: Shape, savedTileOrder: Bool) -> Bool {
        shape != .everyTile && !savedTileOrder
    }

    /// The pins the row honours: none from server 1.51, where the server
    /// keeps only the saved order.
    static func livePinnedIds(_ pinnedIds: Set<String>, savedTileOrder: Bool) -> Set<String> {
        savedTileOrder ? [] : pinnedIds
    }

    private static func key(
        _ id: String?,
        rank: [String: Int],
        pinnedIds: Set<String>,
        savedIndex: Int
    ) -> SortKey {
        let pinned = id.map { pinnedIds.contains($0) } ?? false
        let position = id.flatMap { rank[$0] } ?? Int.max
        return SortKey(group: pinned ? 0 : 1, position: position, savedIndex: savedIndex)
    }

    private struct SortKey: Comparable {
        let group: Int
        let position: Int
        let savedIndex: Int

        static func < (lhs: SortKey, rhs: SortKey) -> Bool {
            (lhs.group, lhs.position, lhs.savedIndex) < (rhs.group, rhs.position, rhs.savedIndex)
        }
    }

    /// How many of `count` tiles stand: all while "All values" is open,
    /// otherwise the row's capacity.
    static func shownCount(count: Int, capacity: Int, expanded: Bool) -> Int {
        expanded ? count : min(count, max(1, capacity))
    }

    /// The tiles that stand for `shape`. Only the plain row stops at its
    /// capacity, the rest waits for "All values". Home D has no "All values",
    /// so every tile the person chose stands there, wrapping into further
    /// rows of the same columns: Blood pressure, Resting heart rate, Sleep
    /// and Mood on the web are the same four tiles on the phone, never the
    /// first two of them.
    static func shownTiles<Item>(_ items: [Item], shape: Shape, capacity: Int, expanded: Bool) -> [Item] {
        guard shape == .row else { return items }
        return Array(items.prefix(shownCount(count: items.count, capacity: capacity, expanded: expanded)))
    }

    /// What Home draws from its tiles.
    enum Shape: Equatable {
        /// Server 1.49 (no `tiles.order`) without plan D: every tile in its
        /// chart form, in the saved order, no row.
        case everyTile
        /// Server 1.50 without plan D, as in build 338: the one row, and
        /// "All values" opens the rest in place in their chart form.
        case row
        /// Home D, as the web's start page (`page-client.tsx`,
        /// `dashboard-tiles.tsx`): every tile the person chose, in the row's
        /// columns and wrapping under it (no "All values", Alex, 29 Nov
        /// 2026), and under them the charts the layout switches on
        /// (``DashboardHomeCharts``).
        case rowAndCharts
    }

    /// Home's shape for the server's `tiles.order` and plan D. On Home D the
    /// row stands even before a snapshot brought `tiles.order`: the tiles then
    /// keep the saved order, and nothing stands twice.
    static func shape(hasServerOrder: Bool, homeD: Bool) -> Shape {
        if homeD { return .rowAndCharts }
        return hasServerOrder ? .row : .everyTile
    }

    /// The columns of the row's grid: closed the closed row's. On Home D the
    /// row's columns for every tile, so the tiles past the first row wrap
    /// under it as on the web, and fewer tiles than the row holds share the
    /// width. `nil` is Today's grid, the tiles in their chart form.
    static func gridColumns(shape: Shape, capacity: Int, shownCount: Int, expanded: Bool) -> Int? {
        switch shape {
        case .everyTile: nil
        case .rowAndCharts: wrappingColumns(capacity: capacity, count: shownCount)
        case .row: expanded ? nil : rowColumns(capacity: capacity, count: shownCount)
        }
    }

    /// Home D's columns for `count` tiles that wrap under the row: the
    /// row's capacity, and one column fewer where that closes the last row
    /// (``HLAdaptiveGrid/closingColumns(base:count:fitting:oddAllowed:)``).
    /// Eight tiles in a row of five stood five over three on the 13-inch
    /// iPad; they stand four over four (#332). Fewer tiles than the row
    /// holds share it. An even row stays even: the open Duo across (919 pt)
    /// holds four, and three would lay the middle tile on the fold.
    static func wrappingColumns(capacity: Int, count: Int) -> Int {
        let base = rowColumns(capacity: capacity, count: count)
        guard count > base else { return base }
        return HLAdaptiveGrid.closingColumns(
            base: base,
            count: count,
            fitting: base,
            oddAllowed: !base.isMultiple(of: 2)
        )
    }

    /// Whether the shape has "All values": only the plain row. Home D shows
    /// its charts under the row instead (Alex, 29 Nov 2026), and every tile
    /// stands without the server order.
    static func offersAllValues(shape: Shape) -> Bool {
        shape == .row
    }

    /// Whether "All values" shows at all: only while some tile does not fit
    /// the row, as on the web.
    static func offersAllValues(count: Int, capacity: Int) -> Bool {
        count > max(1, capacity)
    }
}

/// Home D's charts under the tiles: the web start page's chart row
/// (`chart-tiles.tsx` on `release/v1.50.0`), in the app's chart form (the
/// large tile with its course).
///
/// The web draws a chart for a widget whose chart switch (`visible`) is on and
/// that has data, sorted by the widget's saved `order`; BMI rides the weight
/// widget right behind its chart. The tile switch (`tileVisible`) and
/// `tiles.order` play no part: they decide the row above. A widget the layout
/// does not carry has no chart, as on the web.
enum DashboardHomeCharts {
    /// One of the web's measurement charts: the widget that switches and
    /// orders it, the tile kind the app draws it with, and its place behind
    /// the widget's own chart.
    struct Entry: Equatable {
        let widgetId: String
        let kind: MetricKind
        let offset: Double
    }

    /// The web's measurement charts, in its card order (`CHART_TILES`). The
    /// pulse chart is the resting series when there is one, as the pulse tile
    /// shows it (``DashboardPulseTileSource``). The web's cards without a
    /// measurement (the medication compliance chart, preventive care,
    /// achievements, recent workouts) have no chart form in the app.
    static let catalogue: [Entry] = [
        Entry(widgetId: DashboardWidgetId.weight, kind: .weight, offset: 0),
        Entry(widgetId: DashboardWidgetId.weight, kind: .bmi, offset: 0.5),
        Entry(widgetId: DashboardWidgetId.bp, kind: .bloodPressure, offset: 0),
        Entry(widgetId: DashboardWidgetId.pulse, kind: .pulse, offset: 0),
        Entry(widgetId: DashboardWidgetId.bodyFat, kind: .bodyFat, offset: 0),
        Entry(widgetId: DashboardWidgetId.mood, kind: .mood, offset: 0),
        Entry(widgetId: DashboardWidgetId.sleep, kind: .sleep, offset: 0),
        Entry(widgetId: DashboardWidgetId.steps, kind: .steps, offset: 0)
    ]

    private struct Placed<Item> {
        let order: Double
        let index: Int
        let item: Item
    }

    /// The charts in the web's order. `available` holds the items with data,
    /// keyed by the layout kind that owns them (the pulse slot under
    /// `.pulse`). BMI needs the weight chart's data too, as on the web.
    static func ordered<Item>(
        widgets: [DashboardWidgetConfig],
        available: [MetricKind: Item]
    ) -> [Item] {
        var rows: [String: DashboardWidgetConfig] = [:]
        for widget in widgets where rows[widget.id] == nil {
            rows[widget.id] = widget
        }
        let placed = catalogue.enumerated().compactMap { index, entry -> Placed<Item>? in
            guard let row = rows[entry.widgetId], row.visible,
                  let item = available[entry.kind] else { return nil }
            if entry.kind == .bmi, available[.weight] == nil { return nil }
            return Placed(order: Double(row.order) + entry.offset, index: index, item: item)
        }
        return placed
            .sorted { ($0.order, $0.index) < ($1.order, $1.index) }
            .map(\.item)
    }
}
