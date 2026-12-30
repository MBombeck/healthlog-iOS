import SwiftUI

/// Mood as a calendar of days on ``HLHeatmapGrid``, the grid of the adherence
/// calendar. Only the day's mark is its own: a single-hue ramp of the content
/// ink (`MoodHeatmapPalette`), because mood has no missed or taken. The year
/// and the whole history draw a year of weeks.
///
/// Nothing is drawn below ``minHistoryDays`` or in a window without a single
/// scored day.
struct MoodHeatmapSection: View {
    /// Daily-average spine from `MoodInsights` (ascending by day).
    let dailyAverages: [MoodDailyAverage]
    /// Optional cell-tap callback → host opens that day.
    var onSelectDay: ((Date) -> Void)?
    /// The page's period. The grid follows the page's one period control and
    /// has no switch of its own; `nil` (a host without a period) draws the
    /// canonical twelve weeks.
    var period: MoodPeriod?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    enum Mode: String, CaseIterable {
        case twelveWeeks
        case year
    }

    private nonisolated static let weeks = 12
    /// The columns of the year's grid: 52 weeks and the running one.
    nonisolated static let yearWeeks = 53

    /// The grid mode in effect.
    private var effectiveMode: Mode {
        Self.mode(forPeriod: period)
    }

    /// Pure period → grid rule: the year and the whole history draw the
    /// year-in-pixels grid, every shorter window the week grid.
    nonisolated static func mode(forPeriod period: MoodPeriod?) -> Mode {
        switch period {
        case .year, .all: .year
        case .day, .week, .month, .sixMonths, .none: .twelveWeeks
        }
    }

    /// Column count of the compact grid: the window length in whole weeks
    /// (M → 5, 6M → 26); without a period the canonical 12.
    private var compactWeeks: Int {
        Self.compactWeeks(forPeriod: period)
    }

    /// Pure period → compact-grid week-count rule. Exposed for the unit test:
    /// a page-driven window sizes the grid to exactly that window (rounded up to
    /// whole weeks); `nil` and the year-grid periods fall back to the canonical 12.
    nonisolated static func compactWeeks(forPeriod period: MoodPeriod?) -> Int {
        guard let period, mode(forPeriod: period) == .twelveWeeks else { return weeks }
        return Int((Double(period.rawValue) / Double(HLHeatmapMetrics.daysPerWeek)).rounded(.up))
    }

    /// Pre-roll gate: render the heatmap as soon as there's a *little* history.
    /// Was 90 (B13: hid the headline feature for almost everyone — nobody has a
    /// full quarter of mood entries on a fresh device). A sparse / partial
    /// GitHub-style graph is fine and wanted; 14 days is enough to read as a
    /// grid rather than a single stray dot. The all-empty hint still covers the
    /// genuine zero-entries case.
    nonisolated static let minHistoryDays = 14

    /// The weekday of the top row: Monday as always, or from server 1.51 the
    /// account's first day of the week (``HLWeekStart``).
    private var firstWeekday: Int {
        HLWeekStart.observedDisplayFirstWeekday(fallback: 2)
    }

    /// Fast `startOfDay → bucket` lookup built once per render.
    private var bucketByDay: [Date: Int] {
        var out: [Date: Int] = [:]
        for avg in dailyAverages {
            if let bucket = MoodHeatmapPalette.bucket(forAvg: avg.average) {
                out[avg.day] = bucket
            }
        }
        return out
    }

    var body: some View {
        if !hasEnoughHistory || bucketByDay.isEmpty {
            // 14-day pre-roll gate — hide only on brand-new devices.
            // A window without a single scored day is absent too,
            // rather than a heading over "log your mood on the Capture tab".
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                header
                grid
                legend
            }
            .moodSectionGap(after: HLSpace.sm)
            .opacity(appeared || reduceMotion ? 1 : 0)
            .onAppear {
                guard !reduceMotion else { appeared = true
                    return
                }
                withAnimation(.easeInOut(duration: 0.25)) { appeared = true }
            }
        }
    }

    // MARK: - Header (title + Ø caption)

    private var header: some View {
        // The window is named by the page's period control, not by the
        // heading, and the grid has no switch of its own.
        HLSectionHeader("Mood calendar", rank: .area) {
            if !meanLabel.isEmpty {
                Text(meanLabel)
                    .hlText(.rowSubtitle)
                    .monospacedDigit()
            }
        }
    }

    // MARK: - Grid

    private var grid: some View {
        let weeks = effectiveMode == .year ? Self.yearWeeks : compactWeeks
        let buckets = bucketByDay
        let now = Date.now
        return HLHeatmapGrid(weeks: weeks, firstWeekday: firstWeekday) { row, column in
            let day = HLHeatmapMetrics.date(
                row: row,
                column: column,
                weeks: weeks,
                now: now,
                calendar: .current,
                firstWeekday: firstWeekday
            )
            cell(for: day, bucket: day.flatMap { buckets[$0] })
        }
    }

    // MARK: - Legend (2-glyph, NOT a rainbow — DESIGN-B §1.3)

    private var legend: some View {
        HLChartScaleLegend(
            low: Text(MoodCopy.scoreLabel(1)),
            high: Text(MoodCopy.scoreLabel(5)),
            colors: (1 ... 5).map { MoodHeatmapPalette.fill(forBucket: $0) }
        )
        .padding(.top, HLSpace.xxs)
    }

    // MARK: - Cells

    @ViewBuilder
    private func cell(for date: Date?, bucket: Int?) -> some View {
        let circle = Group {
            if let bucket {
                Circle().fill(MoodHeatmapPalette.fill(forBucket: bucket))
            } else {
                HLHeatmapEmptyMark()
            }
        }
        .accessibilityLabel(accessibilityLabel(for: date, bucket: bucket))
        // Only days with an entry open: an empty day has nothing to show and
        // stays out of the VoiceOver action set. The dots of a year are too
        // small to aim at and stay inert.
        if effectiveMode == .twelveWeeks, let date, bucket != nil, let onSelectDay {
            Button { onSelectDay(date) } label: { circle }
                .buttonStyle(.hlRow)
                .accessibilityHint(Text("Double-tap to open"))
        } else {
            circle
        }
    }

    // MARK: - Gates + labels

    private var hasEnoughHistory: Bool {
        Self.hasEnoughHistory(in: dailyAverages.map(\.day), now: .now)
    }

    /// Pure gate seam (mirrors `ComplianceHeatmapSection.hasEnoughHistory`).
    nonisolated static func hasEnoughHistory(in days: [Date], now: Date) -> Bool {
        HLHeatmapMetrics.hasEnoughHistory(oldest: days.min(), minimumDays: minHistoryDays, now: now)
    }

    private var meanLabel: String {
        guard !dailyAverages.isEmpty else { return "" }
        let mean = dailyAverages.map(\.average).reduce(0, +) / Double(dailyAverages.count)
        return String(localized: "Ø \(HLValueFormat.number(mean, fractionDigits: 1 ... 1))")
    }

    private func accessibilityLabel(for date: Date?, bucket: Int?) -> Text {
        guard let date else { return Text(verbatim: "") }
        let dateStr = HLDateFormat.dayMonth(date)
        if let bucket {
            return Text("\(dateStr): \(MoodCopy.levelLabel(bucket))")
        }
        return Text("\(dateStr): no entry")
    }
}

/// Pure single-hue intensity ramp + bucketer for the mood heatmap (DESIGN-B
/// §1.2/§1.3). "Darker = higher mood." Exposed static for unit-testing.
enum MoodHeatmapPalette {
    /// Daily-average → 5-level bucket. `nil` for no-entry days.
    /// `round(avg)` clamped 1…5 (matches MoodLog `SCORE_TO_MOOD`).
    static func bucket(forAvg avg: Double) -> Int? {
        guard avg > 0 else { return nil }
        return max(1, min(5, Int(avg.rounded())))
    }

    /// Opacity of each level on the single-hue `HLText.primary` ramp. The
    /// lowest level starts at 0.5 so even the worst day keeps 3:1 against
    /// the light page; at 0.22 it nearly vanished (1.45:1).
    static let levelOpacities: [Double] = [0.5, 0.62, 0.74, 0.87, 1.0]
    /// The day without an entry: an inert baseline, not a level.
    static let emptyOpacity = 0.08

    /// Single-hue `HLText.primary` opacity ramp. `nil` → inert empty baseline.
    static func opacity(forBucket bucket: Int?) -> Double {
        guard let bucket, (1 ... 5).contains(bucket) else { return emptyOpacity }
        return levelOpacities[bucket - 1]
    }

    static func fill(forBucket bucket: Int?) -> Color {
        HLText.primary.opacity(opacity(forBucket: bucket))
    }
}
