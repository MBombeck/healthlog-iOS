import SwiftUI

/// Sleep tile with a stages strip (Core / REM / Deep / Awake) — used when
/// the caller has per-stage data (typically pulled from `AIInsightResponse.
/// sleepStages` in `InsightsStore.comprehensive`). Falls back to the plain
/// `HLDashboardTile` shape when no stages are provided.
///
/// The dashboard summary endpoint does NOT include stages today (server
/// PR pending — A3 §7.1). Until then, the simple sleep tile renders via
/// `HLDashboardTile`; this composite component exists ready to swap when
/// stages flow on the wire.
public struct SleepCompositeTile: View {
    public struct StagesBreakdown: Sendable, Equatable {
        public let core: Double // minutes
        public let rem: Double // minutes
        public let deep: Double // minutes
        public let awake: Double // minutes

        public init(core: Double, rem: Double, deep: Double, awake: Double) {
            self.core = core
            self.rem = rem
            self.deep = deep
            self.awake = awake
        }

        public var total: Double {
            core + rem + deep + awake
        }
    }

    private let metric: DashboardMetric
    private let stages: StagesBreakdown?
    /// Matched-geometry namespace
    /// forwarded by `DashboardTileRouter`. The composite tile picks the
    /// duration text as the dominant element (mirrors `HLDashboardTile`'s
    /// value-row source) so the sleep tile participates in the same
    /// shared-element transition into `ChartDetailScreen.HeroStrip` that
    /// every other metric tile does. The stages strip + legend stay
    /// behind — they have no destination peer in the chart-detail hero
    /// today. `nil` under reduce-motion or on surfaces without a host
    /// namespace.
    private let matchedNamespace: Namespace.ID?
    /// 1.5 VERDICTS — the server's verdicts the trend arrow is coloured from.
    private let trendVerdicts: TileTrendVerdicts
    /// `.row` in Home's closed one row: the shared row grid of
    /// ``HLDashboardTile/Size/row`` (title, value on one line, unit under
    /// it, curve at the foot).
    private let size: HLDashboardTile.Size

    public init(
        metric: DashboardMetric,
        stages: StagesBreakdown? = nil,
        matchedNamespace: Namespace.ID? = nil,
        trendVerdicts: TileTrendVerdicts = .none,
        size: HLDashboardTile.Size = .compact
    ) {
        self.metric = metric
        self.stages = stages
        self.matchedNamespace = matchedNamespace
        self.trendVerdicts = trendVerdicts
        self.size = size
    }

    /// The row's sleep value as the web's tile reads it: hours with one
    /// decimal ("7,2"), the unit "h" under it. "—" without a reading.
    nonisolated static func rowHours(_ hours: Double?) -> String {
        guard let hours, hours.isFinite else { return "—" }
        return HLNumberFormat.decimal(hours, fractionDigits: 1)
    }

    /// The unit of ``rowHours(_:)``, the hour symbol the web prints too.
    nonisolated static let rowUnit = "h"

    public var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                header
                if size == .row {
                    rowValue
                    Spacer(minLength: 0)
                    HLTileSparkline(values: metric.sparkline, kind: .sleep)
                } else {
                    composite
                }
            }
            // Fills the height its grid row offers, so the tiles of a row
            // stand equally tall; alone in a column it keeps its own height.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(combinedLabel)
    }

    /// The value of the row: one line, never wrapped, the unit small under it.
    private var rowValue: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Self.rowHours(metric.latestValue))
                .hlText(.tileValue)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .matchedTileGeometry(id: DashboardMatchedGeometryID.value(for: .sleep), in: matchedNamespace)
            Text(verbatim: Self.rowUnit)
                .hlText(.valueUnit)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var composite: some View {
        value
        if let stages, stages.total > 0 {
            // Stages strip + legend remain coloured: they are
            // chart-content (data visualization), not tile chrome.
            // The strip stands in the place of the course and the legend
            // in the place of the meta line, so the tile keeps the anatomy
            // and the height of the metric tiles beside it.
            stagesStrip(stages: stages)
                .frame(height: HLChartStyle.heightCompact)
            stagesLegend(stages: stages)
        } else {
            // C-1 + C-6 + Theme-2.0: fallback sparkline goes
            // monochrome at rest (HLText.tertiary) and pure `.line`
            // (HLSparkline default per R2 §Primitive #3). Routes
            // through the shared `HLTileSparkline` (single sparkline-row
            // code path). Pass `.sleep` so the fallback chart
            // shares the Insights engine + `inkGraphite` ink.
            HLTileSparkline(values: metric.sparkline, kind: .sleep)
            Text(verbatim: " ")
                .hlText(.rowSubtitle)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private var header: some View {
        // The shared tile head with the short name on its one line, as on
        // every metric tile; VoiceOver keeps the full name.
        HLTileHeaderRow(icon: MetricKind.sleep.descriptor.sfSymbol, title: MetricKind.sleep.descriptor.shortTitleText) {
            TrendChip(trend: metric.dashboardTrend, mode: trendVerdicts.mode(for: metric))
        }
    }

    /// Value and unit on one baseline, the same "7,2 h" the closed row
    /// shows, so the tile reads one way in both places and like its
    /// neighbours.
    private var value: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
            Text(Self.rowHours(metric.latestValue))
                .hlText(.tileValue)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                // Shared-element source matching the chart-detail hero
                // (`ChartDetailScreen.HeroStrip`, keyed by `MetricKind.sleep`).
                // Without a namespace (reduce-motion, preview) it is the
                // identity branch of `matchedTileGeometry`.
                .matchedTileGeometry(
                    id: DashboardMatchedGeometryID.value(for: .sleep),
                    in: matchedNamespace
                )
            Text(verbatim: Self.rowUnit)
                .hlText(.valueUnit)
                .lineLimit(1)
        }
    }

    /// Theme-2.0: the four sleep stages now paint a single-accent ramp
    /// built from `HLChartTints` — deep = full series accent, REM = seriesMid
    /// (70% accent), core = seriesLow (40% accent), awake = `HLColor.statusWarn`
    /// (the awake stage is the only clinically-meaningful stage signal — a
    /// long awake band reads as fragmented sleep, so it keeps its warning hue).
    /// Pre-T2-2 used a four-colour rainbow (purpleDeep/metricBP=pink/cyan/
    /// statusWarn=yellow) — that's now collapsed to the accent-ramp +
    /// warning-only-on-awake pattern.
    private func stagesStrip(stages: StagesBreakdown) -> some View {
        let total = stages.total
        return GeometryReader { proxy in
            HStack(spacing: HLSpace.hair) {
                segment(width: proxy.size.width * CGFloat(stages.deep / total), color: HLChartTints.series)
                segment(width: proxy.size.width * CGFloat(stages.rem / total), color: HLChartTints.seriesMid)
                segment(width: proxy.size.width * CGFloat(stages.core / total), color: HLChartTints.seriesLow)
                segment(width: proxy.size.width * CGFloat(stages.awake / total), color: HLColor.statusWarn)
            }
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
        .frame(height: 8)
    }

    private func segment(width: CGFloat, color: Color) -> some View {
        Rectangle()
            .fill(color)
            .frame(width: max(0, width))
    }

    private func stagesLegend(stages: StagesBreakdown) -> some View {
        // swiftlint:disable:next large_tuple
        let entries: [(LocalizedStringResource, Color, Double)] = [
            (LocalizedStringResource("sleep.stage.deep"), HLChartTints.series, stages.deep),
            (LocalizedStringResource("sleep.stage.rem"), HLChartTints.seriesMid, stages.rem),
            (LocalizedStringResource("sleep.stage.core"), HLChartTints.seriesLow, stages.core),
            (LocalizedStringResource("sleep.stage.awake"), HLColor.statusWarn, stages.awake)
        ]
        return HStack(spacing: HLSpace.sm) {
            ForEach(entries.indices, id: \.self) { idx in
                let entry = entries[idx]
                HStack(spacing: HLSpace.xs) {
                    Circle()
                        .fill(entry.1)
                        .frame(width: 6, height: 6)
                    Text(entry.0)
                        .hlText(.chartMark)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
    }

    private var combinedLabel: Text {
        let title = String(localized: MetricKind.sleep.descriptor.title)
        let direction: String? = switch metric.dashboardTrend {
        case .up: String(localized: "Trend rising")
        case .down: String(localized: "Trend falling")
        case .flat: String(localized: "Trend stable")
        case .unknown: nil
        }
        let trend = direction.map { $0 + metric.spokenVerdictSuffix(trendVerdicts) }
        if let stages, stages.total > 0 {
            let primary = metric.formattedPrimary()
            let stageDescription = String(
                localized:
                "dashboard.sleep.a11y.stages \(title) \(primary) \(Int(stages.deep)) \(Int(stages.rem)) \(Int(stages.core)) \(Int(stages.awake))"
            )
            return Text([stageDescription, trend].compactMap { $0 }.joined(separator: " "))
        }
        let valueDescription = "\(title): \(metric.formattedPrimary())"
        return Text([valueDescription, trend].compactMap { $0 }.joined(separator: " "))
    }
}

// MARK: - Previews

#Preview("Sleep — with stages") {
    let metric = DashboardMetric(
        id: "sleep",
        kind: .sleep,
        title: "Sleep",
        latestValue: 7.5,
        secondaryValue: nil,
        unit: "h",
        trend: .flat,
        sparkline: [7.0, 7.25, 7.5, 7.0, 7.75, 7.5, 7.5],
        updatedAt: Date()
    )
    SleepCompositeTile(
        metric: metric,
        stages: .init(core: 240, rem: 90, deep: 60, awake: 10)
    )
    .padding()
    .hlScreenBackground()
}

#Preview("Sleep — no stages (fallback)") {
    let metric = DashboardMetric(
        id: "sleep",
        kind: .sleep,
        title: "Sleep",
        latestValue: 7.5,
        secondaryValue: nil,
        unit: "h",
        trend: .flat,
        sparkline: [7.0, 7.25, 7.5, 7.0, 7.75, 7.5, 7.5],
        updatedAt: Date()
    )
    SleepCompositeTile(metric: metric, stages: nil)
        .padding()
        .hlScreenBackground()
}
