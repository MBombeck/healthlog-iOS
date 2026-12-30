import SwiftUI

// MARK: - Chart height by role

// Apart from the tokens in `Tokens+Charts.swift`: those are compiled into the
// widgets as well, and this rule reads the page layout (`HLLayout`), which
// only the app has.

public extension HLChartStyle {
    /// The share of the visible page height a main chart takes on a wide
    /// page.
    static let mainWideShare: CGFloat = 0.4
    /// The tallest a main chart grows (#347): on a 13-inch window the
    /// share alone gave 480 pt and pushed everything after the chart off the
    /// page.
    static let mainMaximumHeight: CGFloat = 360
    /// The chart width from which a main chart grows with the visible page
    /// height: the side-by-side width less the page margins (704). Between
    /// two modules and this width the metric page has its pairs and a chart
    /// of the regular height.
    static let mainGrowthMinimumWidth: CGFloat = HLLayout.sideBySideMinimum - 2 * HLLayout.pageMargin
    /// The course line of a score page: a line without axes, taller than a
    /// tile's line because it is the card's one content.
    static let heightCourse: CGFloat = 64

    /// How tall a chart in `role` stands. The role decides, never the
    /// screen: a ``HLChartRole/main`` chart keeps ``heightRegular`` on the
    /// phone and in narrow windows and takes ``mainWideShare`` of the
    /// visible height (between the regular height and
    /// ``mainMaximumHeight``) once its own
    /// width reaches ``mainGrowthMinimumWidth``. Every other role has one
    /// fixed height on every device.
    ///
    /// - Parameters:
    ///   - visibleHeight: the visible height of the page, from
    ///     `containerRelativeFrame(.vertical)`. Only the main chart reads it.
    ///   - width: the width the chart's card is given. Only the main chart
    ///     reads it.
    static func height(
        _ role: HLChartRole = .main,
        visibleHeight: CGFloat = .infinity,
        width: CGFloat = 0
    ) -> CGFloat {
        switch role {
        case .main:
            guard width >= mainGrowthMinimumWidth, visibleHeight.isFinite else { return heightRegular }
            return min(mainMaximumHeight, max(heightRegular, (visibleHeight * mainWideShare).rounded()))
        case .side:
            return heightRegular
        case .line:
            return heightCompact
        case .course:
            return heightCourse
        }
    }
}

/// The part a chart plays on its page. Charts of one role have one height
/// on a page, whatever the screen.
public enum HLChartRole: CaseIterable, Sendable {
    /// The page's one main chart (the trend card of a metric page). It
    /// grows with the page on a wide window.
    case main
    /// Every other chart with axes: the pulse over the day, the same-time
    /// comparison, the lab overlay, a correlation, the hypnogram, a
    /// biomarker's or a nutrient's course. Always the regular height.
    case side
    /// The line without axes in a tile or a small card.
    case line
    /// The course line of a score page.
    case course
}
