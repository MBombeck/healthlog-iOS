import Foundation

/// **What the app holds and what it sends are two layouts.**
///
/// The server keeps every preference a PUT leaves out, so a save sends the
/// widgets and only the preference it changes. The layout the app holds is
/// the whole one: what stood before plus the change. Every editing helper
/// returns that whole layout, and ``wireBody(sending:)`` is the one place
/// that thins it for the request. A thinned layout shown as the app's own
/// state made the top card, the rings and "All values" jump back to their
/// defaults until the answer came.
public extension DashboardWidgetLayout {
    /// The preferences beside the widgets, each sent only by the save that
    /// changes it.
    enum Preference: CaseIterable, Sendable {
        case selectedScoreRings
        case heroRingOrder
        case enabledHeroItemKinds
        case todayCardVisible
        case tilesExpanded
    }

    /// A copy with the given changes. Whatever is not named rides through,
    /// the server's token included.
    internal func changing(
        widgets: [DashboardWidgetConfig]? = nil,
        selectedScoreRings: [String]? = nil,
        heroRingOrder: [String]? = nil,
        enabledHeroItemKinds: [String]? = nil,
        todayCardVisible: Bool? = nil,
        tilesExpanded: Bool? = nil
    ) -> DashboardWidgetLayout {
        DashboardWidgetLayout(
            version: version,
            widgets: widgets ?? self.widgets,
            selectedScoreRings: selectedScoreRings ?? self.selectedScoreRings,
            heroRingOrder: heroRingOrder ?? self.heroRingOrder,
            heroRingsVersion: heroRingsVersion,
            enabledHeroItemKinds: enabledHeroItemKinds ?? self.enabledHeroItemKinds,
            todayCardVisible: todayCardVisible ?? self.todayCardVisible,
            tilesExpanded: tilesExpanded ?? self.tilesExpanded,
            updatedAt: updatedAt
        )
    }

    /// **The body of a PUT**: version, widgets and the named preferences.
    /// Every other preference is left out, so the server keeps what it has
    /// (a choice made on the web in the meantime included). Never the
    /// app's own state: only the request reads it.
    ///
    /// `sendsRowPins == false` (server 1.51, `dashboard.saved-tile-order`)
    /// leaves `widgets[].pinned` out: that server drops it unread.
    func wireBody(
        sending preferences: Set<Preference> = [],
        sendsRowPins: Bool = !ServerFeatureKeys.isOpen(.dashboardSavedTileOrder)
    ) -> DashboardWidgetLayout {
        DashboardWidgetLayout(
            version: version,
            widgets: sendsRowPins ? widgets : widgets.map { row in
                DashboardWidgetConfig(id: row.id, visible: row.visible, tileVisible: row.tileVisible, order: row.order)
            },
            selectedScoreRings: preferences.contains(.selectedScoreRings) ? selectedScoreRings : nil,
            heroRingOrder: preferences.contains(.heroRingOrder) ? heroRingOrder : nil,
            enabledHeroItemKinds: preferences.contains(.enabledHeroItemKinds) ? enabledHeroItemKinds : nil,
            todayCardVisible: preferences.contains(.todayCardVisible) ? todayCardVisible : nil,
            tilesExpanded: preferences.contains(.tilesExpanded) ? tilesExpanded : nil
        )
    }
}
