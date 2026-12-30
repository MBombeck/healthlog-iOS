import SwiftUI

extension HLDashboardTile {
    /// What the tile shows, decided in one place for the figure, the day it
    /// belongs to, the emptiness and the spoken label. The tile used to repeat
    /// the rules of ``MetricDisplay`` for its figure and to memoize the line
    /// beside it, so the two could disagree.
    var display: MetricDisplay {
        MetricDisplay(
            metric: metric,
            dataState: dataState,
            liveTodayStepsOverride: liveTodayStepsOverride,
            units: unitPreferences
        )
    }

    /// The line under the course.
    ///
    /// An empty tile's dash already says "no data", so the line only
    /// paints when it gives a reason: an old last reading or a source filter.
    /// VoiceOver keeps "No data yet" through the tile's own label.
    func contextLine(_ display: MetricDisplay) -> String? {
        switch dataState {
        case .empty(.outsideRange), .empty(.sourceFiltered):
            display.secondaryLine
        default:
            display.isEmptyForDisplay ? nil : display.secondaryLine
        }
    }
}
