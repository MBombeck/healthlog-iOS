/// Which column a section of the Insights overview stands in on a wide page
/// (#348): what is read stands left (the health scores, the briefing, the
/// signals, the relationships), the values stand right. The overview and the
/// order editor ask this one rule, so the editor's two groups are the two
/// columns.
enum InsightsOverviewColumns {
    static func side(of sectionID: String) -> HLPageColumnSide {
        switch sectionID {
        case InsightsLayoutSectionId.vitals,
             InsightsLayoutSectionId.trends,
             InsightsLayoutSectionId.cycleSummary,
             InsightsLayoutSectionId.breathing,
             InsightsLayoutSectionId.labsChanges,
             InsightsLayoutSectionId.ecg:
            .trailing
        default:
            .leading
        }
    }

    /// `ids` with the ones of `side` moved as `newOrder` says; every other id
    /// keeps the slot it has, so arranging one column never moves the other.
    static func reordering(_ ids: [String], side: HLPageColumnSide, to newOrder: [String]) -> [String] {
        var next = newOrder.makeIterator()
        return ids.map { Self.side(of: $0) == side ? (next.next() ?? $0) : $0 }
    }
}
