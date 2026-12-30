import Foundation

/// Which of Home's metrics have no value to show, for the line at the end of
/// the grid (``HLEmptyValuesRow``, #344), as pure functions.
enum DashboardEmptyValues {
    /// Whether the tile of `metric` would stand with a dash for good: its
    /// state is settled and empty. A tile still loading, or one whose load
    /// failed, is not called empty.
    static func isEmpty(
        _ metric: DashboardMetric,
        state: MetricDataState?,
        liveTodaySteps: Double? = nil
    ) -> Bool {
        guard case .empty = state else { return false }
        switch metric.kind {
        // The sleep tile reads the summary's last night, not the state.
        case .sleep: return metric.latestValue == nil
        // Steps walked today are a value, whatever the server holds.
        case .steps: return liveTodaySteps == nil
        default: return true
        }
    }

    /// The tiles that stay in the grid. While the line stands (`isSummedUp`)
    /// the empty ones leave it; otherwise the grid is untouched.
    static func standing(
        _ slots: [DashboardPulseTileSource.Slot],
        states: [MetricKind: MetricDataState],
        liveTodaySteps: Double? = nil,
        isSummedUp: Bool
    ) -> [DashboardPulseTileSource.Slot] {
        guard isSummedUp else { return slots }
        return slots.filter { !isEmpty($0.metric, state: states[$0.metric.kind], liveTodaySteps: liveTodaySteps) }
    }

    /// The metrics the line names, in the order given, each once: the empty
    /// ones among `slots` that no tile of the page shows.
    static func missing(
        _ slots: [DashboardPulseTileSource.Slot],
        states: [MetricKind: MetricDataState],
        liveTodaySteps: Double? = nil
    ) -> [MetricKind] {
        var seen: Set<MetricKind> = []
        return slots.compactMap { slot in
            let kind = slot.metric.kind
            guard isEmpty(slot.metric, state: states[kind], liveTodaySteps: liveTodaySteps),
                  seen.insert(kind).inserted else { return nil }
            return kind
        }
    }
}
