import SwiftUI

/// The measures and dates of the calendar heatmap (``HLHeatmapGrid``) as pure
/// functions: weeks as columns, weekdays as rows, today in the last column.
enum HLHeatmapMetrics {
    static let daysPerWeek = 7
    /// The largest a day's dot grows. A wide page shows the same dots as the
    /// phone, not larger ones.
    static let maximumSide: CGFloat = 10
    /// The side of a dot in the legend under the grid.
    static let legendSide: CGFloat = 8
    /// The fill of a day without anything to show.
    static let emptyFill = HLText.primary.opacity(0.08)
    /// The widest a week column grows: on a wide page the weeks stay a compact
    /// block beside their weekday letters instead of spreading a few dots.
    static let maximumColumn: CGFloat = 28
    /// The most weeks drawn with the regular gap and a letter on every row; a
    /// year stands closer and names every other day.
    static let regularWeeks = 26

    /// Gap between two days, across and down.
    static func gap(weeks: Int) -> CGFloat {
        weeks > regularWeeks ? HLSpace.hair : HLSpace.xxs
    }

    /// The width of one week column in `width`: an even share, never over
    /// ``maximumColumn``, never under a point.
    static func column(width: CGFloat, weeks: Int) -> CGFloat {
        guard weeks > 0, width.isFinite else { return 1 }
        let gap = gap(weeks: weeks)
        return min(maximumColumn, max(1, (width + gap) / CGFloat(weeks) - gap))
    }

    /// The side of a day's dot in `width`: the column's width, at most
    /// ``maximumSide``, so the grid never runs out of its card.
    static func side(width: CGFloat, weeks: Int) -> CGFloat {
        min(maximumSide, column(width: width, weeks: weeks))
    }

    /// Whether a row carries its weekday letter: every row up to
    /// ``regularWeeks``, every other one in a year, whose rows are too low
    /// for a letter each.
    static func showsLabel(row: Int, weeks: Int) -> Bool {
        weeks <= regularWeeks || row.isMultiple(of: 2)
    }

    /// How many days before today the cell lies; `nil` for a day still ahead.
    /// `today` is a `Calendar` weekday (1 = Sunday).
    static func daysBack(row: Int, column: Int, weeks: Int, today: Int, firstWeekday: Int) -> Int? {
        let days = (weeks - 1 - column) * daysPerWeek + HLWeekStart.rowIndex(of: today, first: firstWeekday) - row
        return days >= 0 ? days : nil
    }

    /// The start of the cell's day in `calendar`; `nil` for a day still ahead.
    static func date(row: Int, column: Int, weeks: Int, now: Date, calendar: Calendar, firstWeekday: Int) -> Date? {
        let today = calendar.startOfDay(for: now)
        guard let back = daysBack(
            row: row,
            column: column,
            weeks: weeks,
            today: calendar.component(.weekday, from: today),
            firstWeekday: firstWeekday
        ) else { return nil }
        return calendar.date(byAdding: .day, value: -back, to: today)
    }

    /// Whether the oldest recorded day lies at least `minimumDays` back, so
    /// the grid shows a course and not a few stray dots.
    static func hasEnoughHistory(oldest: Date?, minimumDays: Int, now: Date, calendar: Calendar = .current) -> Bool {
        guard let oldest else { return false }
        let elapsed = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: oldest),
            to: calendar.startOfDay(for: now)
        ).day ?? 0
        return elapsed >= minimumDays
    }
}

/// **The one calendar heatmap**: one dot per day, weeks as columns, weekdays
/// as rows, today in the last column. Adherence and mood stand on it, so both
/// have the same dots, gaps and weekday letters.
///
/// The grid owns the measures, the weekday letters and the empty day; a
/// screen gives the day's mark (it fills the room it is given) and what a tap
/// does. The dot follows the width the grid is offered, in the layout pass:
/// nothing is stored, nothing jumps after the first frame.
struct HLHeatmapGrid<Mark: View>: View {
    let weeks: Int
    /// The `Calendar` weekday of the top row.
    let firstWeekday: Int
    @ViewBuilder let mark: (_ row: Int, _ column: Int) -> Mark

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Weekday letters in `Calendar` order, Sunday first.
    private static var weekdayLetters: [String] {
        let calendar = Calendar.autoupdatingCurrent
        let letters = calendar.veryShortWeekdaySymbols
        return letters.count == HLHeatmapMetrics.daysPerWeek ? letters : calendar.shortWeekdaySymbols
    }

    var body: some View {
        // The dots do not grow with the text, so at the accessibility sizes
        // the letters go instead of standing in rows too low for them.
        let showsLetters = !dynamicTypeSize.isAccessibilitySize
        HLHeatmapLayout(weeks: weeks, hasLetters: showsLetters) {
            if showsLetters {
                let letters = HLWeekStart.rotated(Self.weekdayLetters, first: firstWeekday)
                ForEach(0 ..< HLHeatmapMetrics.daysPerWeek, id: \.self) { row in
                    let shown = HLHeatmapMetrics.showsLabel(row: row, weeks: weeks)
                    Text(verbatim: shown && row < letters.count ? letters[row] : "")
                        .hlText(.chartMark)
                        .fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.large)
                        .accessibilityHidden(true)
                }
            }
            ForEach(0 ..< HLHeatmapMetrics.daysPerWeek * weeks, id: \.self) { index in
                mark(index / weeks, index % weeks)
            }
        }
        // One group for VoiceOver, not a scatter of days between the rows of
        // the card.
        .accessibilityElement(children: .contain)
    }
}

/// Places seven letters (when there are any) and `7 * weeks` marks, row by
/// row.
struct HLHeatmapLayout: Layout {
    let weeks: Int
    let hasLetters: Bool

    private func letterColumn(_ subviews: Subviews) -> CGFloat {
        guard hasLetters else { return 0 }
        let widest = subviews.prefix(HLHeatmapMetrics.daysPerWeek).map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return widest + HLSpace.xs
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let letters = letterColumn(subviews)
        let gap = HLHeatmapMetrics.gap(weeks: weeks)
        let ideal = letters + CGFloat(weeks) * (HLHeatmapMetrics.maximumSide + gap) - gap
        let width = proposal.width ?? ideal
        let side = HLHeatmapMetrics.side(width: width - letters, weeks: weeks)
        let rows = CGFloat(HLHeatmapMetrics.daysPerWeek)
        return CGSize(width: width, height: rows * side + (rows - 1) * gap)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let letters = letterColumn(subviews)
        let gap = HLHeatmapMetrics.gap(weeks: weeks)
        let room = bounds.width - letters
        let column = HLHeatmapMetrics.column(width: room, weeks: weeks)
        let side = HLHeatmapMetrics.side(width: room, weeks: weeks)
        let first = hasLetters ? HLHeatmapMetrics.daysPerWeek : 0
        for row in 0 ..< min(first, subviews.count) {
            subviews[row].place(
                at: CGPoint(x: bounds.minX + letters - HLSpace.xs, y: bounds.minY + CGFloat(row) * (side + gap) + side / 2),
                anchor: .trailing,
                proposal: .unspecified
            )
        }
        for (index, mark) in subviews.dropFirst(first).enumerated() {
            mark.place(
                at: CGPoint(
                    x: bounds.minX + letters + CGFloat(index % weeks) * (column + gap) + column / 2,
                    y: bounds.minY + CGFloat(index / weeks) * (side + gap) + side / 2
                ),
                anchor: .center,
                proposal: ProposedViewSize(width: side, height: side)
            )
        }
    }
}

/// A day without anything to show: the quiet dot both heatmaps share.
struct HLHeatmapEmptyMark: View {
    var body: some View {
        Circle()
            .fill(HLHeatmapMetrics.emptyFill)
            .overlay { Circle().strokeBorder(HLText.primary.opacity(0.12), lineWidth: 0.5) }
    }
}

#Preview("HLHeatmapGrid") {
    VStack(spacing: HLLayout.cardGap) {
        ForEach([5, 12, 26, 53], id: \.self) { weeks in
            HLCard {
                HLHeatmapGrid(weeks: weeks, firstWeekday: 2) { row, column in
                    if (row + column).isMultiple(of: 3) {
                        HLHeatmapEmptyMark()
                    } else {
                        Circle().fill(HLText.primary)
                    }
                }
            }
        }
    }
    .padding(HLLayout.pageInsets)
    .background(HLSurface.primary)
}
