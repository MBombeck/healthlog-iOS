import Foundation

/// Server 1.50: Home shows one row of tiles, the rest under "All values"
/// (HealthLog#1577). The layout carries the two choices behind it: which tiles
/// always make the row (`widgets[].pinned`) and whether "All values" is open
/// (`tilesExpanded`).
public extension DashboardWidgetLayout {
    /// **Open or close "All values"** (`tilesExpanded`): the whole layout
    /// with that one change. Its save sends the field
    /// (``wireBody(sending:)`` with `.tilesExpanded`), no other does.
    func settingTilesExpanded(_ expanded: Bool) -> DashboardWidgetLayout {
        changing(tilesExpanded: expanded)
    }

    /// Whether "All values" is open: only an explicit `true`, an absent field
    /// (an older server, the default) is closed.
    var resolvedTilesExpanded: Bool {
        tilesExpanded == true
    }

    /// **Pin or unpin a tile to the row** (`pinned`). Every other row and its
    /// pin ride through unchanged. No-op (an equal layout) for an unknown id.
    func settingRowPinned(forId id: String, pinned: Bool) -> DashboardWidgetLayout {
        guard widgets.contains(where: { $0.id == id }) else { return self }
        let updated = widgets.map { row -> DashboardWidgetConfig in
            guard row.id == id else { return row }
            return DashboardWidgetConfig(
                id: row.id,
                visible: row.visible,
                tileVisible: row.tileVisible,
                order: row.order,
                pinned: pinned
            )
        }
        return changing(widgets: updated)
    }

    /// The ids of the rows pinned to the row.
    var rowPinnedIds: Set<String> {
        Set(widgets.filter(\.isRowPinned).map(\.id))
    }
}
