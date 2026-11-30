import SwiftUI
import UIKit

/// How the rows of the full chart share its height.
///
/// The full chart shows every lane and every value line at once, without
/// scrolling: the bar rows keep a fixed measure, the value lines share what
/// is left. The more rows, the lower they get, in three steps: comfortable
/// rows as on the page, then tight bar rows, then the value's name and
/// number on one line. Only when even that does not fit do the rows keep a
/// readable measure and the chart scrolls.
///
/// Pure, so the rule is tested at every height and text size.
struct TimelineFullChartLayout: Equatable {
    /// The row measures the board draws with.
    let density: TimelineDensity
    /// The rows do not fit at their smallest measure: the chart scrolls.
    let scrolls: Bool

    /// The line heights of the names at a text size, in points.
    struct TextLines: Equatable, Sendable {
        /// The name of a lane or a value line (`rowTitle`).
        let title: CGFloat
        /// The value under a name (`rowSubtitle`).
        let value: CGFloat

        /// Apple's type ramp at a text size.
        static func at(_ typeSize: DynamicTypeSize) -> TextLines {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
            let line = { (style: UIFont.TextStyle) in
                UIFont.preferredFont(forTextStyle: style, compatibleWith: traits).lineHeight.rounded(.up)
            }
            return TextLines(title: line(.subheadline), value: line(.caption1))
        }
    }

    /// The smallest plot of a value line: lower, a curve reads as a rule.
    static let minimumPlot: CGFloat = 26

    /// One way to set the rows, from roomy to tight.
    private struct Step {
        let laneRow: CGFloat
        let rowPadding: CGFloat
        let oneLineNames: Bool
        /// The lowest a value row may get in this step.
        let minimumValueRow: CGFloat
    }

    /// The rows for a chart `height` points high.
    ///
    /// - Parameters:
    ///   - lanes: the number of bar rows of every lane, top to bottom.
    ///   - values: the number of value lines.
    ///   - labelColumn: the width of the name column where it is fixed.
    static func fit(
        height: CGFloat,
        style: TimelineLayoutStyle,
        lanes: [Int],
        values: Int,
        typeSize: DynamicTypeSize,
        lines: TextLines,
        labelColumn: CGFloat? = nil
    ) -> TimelineFullChartLayout {
        let extra = TimelineDensity.nameLineHeight(typeSize) - TimelineDensity.nameLineHeight(.large)
        let roomy = TimelineDensity.regular.laneRow + extra
        let tight = TimelineDensity.short.laneRow + extra
        let twoLines = lines.title + lines.value + 2 * HLSpace.xxs
        var steps: [Step]
        switch style {
        case .board:
            steps = [
                Step(
                    laneRow: roomy, rowPadding: HLSpace.xs, oneLineNames: false,
                    minimumValueRow: max(TimelineDensity.regular.valueRow, twoLines + 2 * HLSpace.xs)
                ),
                Step(laneRow: tight, rowPadding: 0, oneLineNames: false, minimumValueRow: twoLines),
                Step(
                    laneRow: tight, rowPadding: 0, oneLineNames: true,
                    minimumValueRow: max(minimumPlot, lines.title + HLSpace.xs)
                )
            ]
        case .stacked:
            let around = stackedValueRow(plot: 0, lines: lines)
            steps = [
                Step(
                    laneRow: roomy, rowPadding: HLSpace.xs, oneLineNames: false,
                    minimumValueRow: around + TimelineMetrics.valuePlotHeight
                ),
                Step(laneRow: tight, rowPadding: HLSpace.xs, oneLineNames: false, minimumValueRow: around + minimumPlot)
            ]
        }
        for step in steps {
            let rest = height - fixedHeight(style: style, lanes: lanes, values: values, step: step, lines: lines)
            guard rest >= CGFloat(values) * step.minimumValueRow else { continue }
            let valueRow = values > 0 ? (rest / CGFloat(values)).rounded(.down) : step.minimumValueRow
            return TimelineFullChartLayout(
                density: density(step, valueRow: valueRow, style: style, lines: lines, labelColumn: labelColumn),
                scrolls: false
            )
        }
        // Nothing fits: readable rows, and the chart scrolls. Not the
        // tightest step: a chart that scrolls anyway keeps name and value.
        let step = steps[min(1, steps.count - 1)]
        return TimelineFullChartLayout(
            density: density(step, valueRow: step.minimumValueRow, style: style, lines: lines, labelColumn: labelColumn),
            scrolls: true
        )
    }

    /// The height the board takes with `density`: the sum the fit keeps
    /// within the chart's height.
    static func contentHeight(
        density: TimelineDensity,
        style: TimelineLayoutStyle,
        lanes: [Int],
        values: Int,
        lines: TextLines
    ) -> CGFloat {
        let step = Step(
            laneRow: density.laneRow, rowPadding: density.rowPadding, oneLineNames: density.oneLineNames, minimumValueRow: 0
        )
        return fixedHeight(style: style, lanes: lanes, values: values, step: step, lines: lines)
            + CGFloat(values) * density.valueRow
    }

    /// Everything but the value rows: the axis, the lanes and the rule
    /// between lanes and values.
    private static func fixedHeight(
        style: TimelineLayoutStyle,
        lanes: [Int],
        values: Int,
        step: Step,
        lines: TextLines
    ) -> CGFloat {
        let rule = !lanes.isEmpty && values > 0 ? 1 + 2 * HLSpace.xs : 0
        let laneHeights = lanes.map { rows -> CGFloat in
            switch style {
            // The name stands beside its rows and may be the taller of the two.
            case .board: max(CGFloat(rows) * step.laneRow, lines.title + step.rowPadding) + 2 * step.rowPadding
            // The name stands above its rows.
            case .stacked: lines.title + CGFloat(rows) * step.laneRow + 2 * HLSpace.xs
            }
        }
        return TimelineMetrics.axisHeight + laneHeights.reduce(0, +) + rule
    }

    /// A value row where the name stands above its plot.
    private static func stackedValueRow(plot: CGFloat, lines: TextLines) -> CGFloat {
        2 * HLSpace.xs + lines.title + HLSpace.xxs + plot
    }

    private static func density(
        _ step: Step,
        valueRow: CGFloat,
        style: TimelineLayoutStyle,
        lines: TextLines,
        labelColumn: CGFloat?
    ) -> TimelineDensity {
        TimelineDensity(
            laneRow: step.laneRow,
            valuePlot: max(minimumPlot - HLSpace.xs, valueRow - HLSpace.xs),
            valueRow: valueRow,
            labelColumn: labelColumn,
            rowPadding: step.rowPadding,
            card: false,
            stackedPlot: style == .stacked ? valueRow - stackedValueRow(plot: 0, lines: lines) : TimelineMetrics.valuePlotHeight,
            isFitted: true,
            oneLineNames: step.oneLineNames
        )
    }
}
