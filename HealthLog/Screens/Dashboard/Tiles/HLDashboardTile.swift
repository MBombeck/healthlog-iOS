import SwiftUI

/// Dashboard metric tile — the canonical layout for every metric rendered
/// on the Dashboard grid. Uses `MetricKindDescriptor` (the v0.4.0 registry)
/// as the source of truth for icon, tint, title, unit, format, and trend
/// polarity, but renders with the lighter v0.3.0 visual aesthetic the user
/// preferred over the heavier v0.4.0 first-cut.
///
/// **Layout** (1×1 cell inside a 2-column `LazyVGrid`):
///
/// ```
/// ┌────────────────────────────┐
/// │ ◐ Gewicht           ↓     │ ← icon + title + trend chip
/// │ 72,4 kg                    │ ← primary value (rounded-bold) + unit
/// │ ╱╲╱╲╱                      │ ← 7-day sparkline (area, 36pt tall)
/// └────────────────────────────┘
/// ```
///
/// **What v0.4.0-revert removed (user feedback 2026-05-15):**
/// - Big "—" + empty-state-copy block — felt heavy for tiles that simply
///   have no data yet; the `boneMass` tile took as much room as one with
///   real numbers. Empty value collapses to a single em-dash inline.
/// - Bottom-right `ProvenanceChip` ("Health App") inside the sparkline
///   row — redundant noise; provenance now surfaces only in the
///   drill-down detail screen.
///
/// **What stays from v0.4.0:**
/// - `MetricKindDescriptor` registry resolution (single source of truth)
/// - Polarity-aware `TrendChip` (now monochrome by default, red only on
///   adverse trend — see TrendChip type-doc for C-5 flattening rationale)
/// - Combined accessibility label + drill-down hint
///
/// **Accessibility:** `accessibilityElement(children: .combine)` with a
/// composed VoiceOver label — "Schritte heute: 8.234. Trend steigend.
/// Doppeltippen für Details." Respects Dynamic Type up to AX5 via
/// `@ScaledMetric`.
public struct HLDashboardTile: View {
    public enum Size {
        case compact // 1×1 grid cell
        case wide // 1×2 (spans both columns)
        /// One cell of Home's closed one row (server 1.50): the same tile
        /// with short title, value, unit and curve only, so two stand side
        /// by side on the phone. The context line, the averages and the
        /// target band wait for "All values", where the tile stands in full.
        case row
    }

    // `metric` / `dataState` / `liveTodayStepsOverride` are
    // `internal` (not `private`) so the context-line memo extension in
    // `HLDashboardTile+ContextLine.swift` can read them. They remain
    // immutable `let`s set only at init.
    let metric: DashboardMetric
    private let descriptor: MetricKindDescriptor
    private let size: Size
    /// Unified data-state for this tile's metric, sourced from
    /// `DashboardStore.metricStates[metric.kind]`. The PA4 fix: the tile's
    /// empty-vs-ready predicate routes through this state — populated by
    /// the SAME `/api/measurements` call the chart-detail screen consumes
    /// — so the tile can never claim "no data" when the detail can show it.
    ///
    /// Defaults to `.unknown` for callers that haven't migrated yet
    /// (previews + tests). In that fall-through mode the tile resolves
    /// emptiness from `metric.latestValue` as before — same behaviour as
    /// pre-PB5 builds.
    let dataState: MetricDataState
    /// Matched-geometry namespace owned
    /// by `DashboardScreen`. When non-nil, the value text becomes the
    /// source of a shared-element transition that lifts into the
    /// `ChartDetailScreen.HeroStrip` number on tap. `nil` under
    /// reduce-motion + on surfaces that don't host a namespace (previews,
    /// snapshot tests, Charts list path).
    private let matchedNamespace: Namespace.ID?
    /// HK-direct today step total, supplied
    /// by `DashboardScreen` via `LiveHealthKitTodayStore`. Honored only
    /// when `metric.kind == .steps`. `nil` falls through to the existing
    /// summary / dataState path so the rest of the tile cohort is
    /// unaffected.
    let liveTodayStepsOverride: Double?

    /// Build 7 / item 7.1 — the web dashboard tile (`trend-card.tsx`) ships a
    /// 7-/30-day average sub-row on every card. `avg7`/`avg30` are the
    /// server-canonical averages projected from `ComprehensiveDigest.summaries`
    /// by `DashboardTileTargetResolver`; the tile formats + unit-converts them
    /// through the SAME `formatScalar` path as its headline value so the sub-row
    /// and the value can't drift on units/rounding. Both `nil` (previews, tests,
    /// the sleep composite path, cold-launch before the digest lands) → the
    /// sub-row is omitted, identical to the pre-7.1 tile.
    let avg7: Double?
    let avg30: Double?
    /// Build 7 / item 7.1 — optional target band ("Zielband"), the BP-style
    /// in-range rail carried to every ranged tile (analog to the web tile's
    /// range-coloured averages + the Insights target tiles). `nil` → no band,
    /// exactly as BP omits it when no target is configured.
    let targetBand: RangeBand?
    /// 1.5 VERDICTS — the server's verdicts the trend arrow is coloured from
    /// (target, `tiles.directions`, the card's own `trendSentiment`).
    let trendVerdicts: TileTrendVerdicts
    /// The server's verdict on the means against the target range (1.50).
    let deviation: DashboardTileDeviation

    /// User display-unit prefs, injected at the dashboard root.
    /// Drives weight/BP/glucose conversion + the unit suffix shown below the
    /// value. Defaults to `.standard` (canonical SI) for previews/tests.
    /// `internal` so the context-line memo extension can read it.
    @Environment(\.unitPreferences) var unitPreferences

    /// `provenance` is accepted for source-compat with existing call sites
    /// but no longer rendered — see the type-level doc for the v0.4.0-revert
    /// rationale.
    public init(
        metric: DashboardMetric,
        provenance _: MeasurementSource? = nil,
        size: Size = .compact,
        dataState: MetricDataState = .unknown,
        matchedNamespace: Namespace.ID? = nil,
        liveTodayStepsOverride: Double? = nil,
        avg7: Double? = nil,
        avg30: Double? = nil,
        targetBand: RangeBand? = nil,
        trendVerdicts: TileTrendVerdicts = .none,
        deviation: DashboardTileDeviation = .none
    ) {
        self.metric = metric
        descriptor = metric.kind.descriptor
        self.size = size
        self.dataState = dataState
        self.matchedNamespace = matchedNamespace
        self.liveTodayStepsOverride = liveTodayStepsOverride
        self.avg7 = avg7
        self.avg30 = avg30
        self.targetBand = targetBand
        self.trendVerdicts = trendVerdicts
        self.deviation = deviation
    }

    public var body: some View {
        // One projection per pass: the figure, its day and the spoken label
        // come from the same moment.
        let display = display
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                headerRow
                valueRow(display)
                if size == .row {
                    // The day of a total that is not today's stands with it
                    // here too; the other meta lines wait for the full tile.
                    if let day = display.totalDay {
                        contextText(day)
                    }
                    // The server's deviation line (#203) stands with the
                    // value; the row has no meta lines.
                    deviationLineIfAny(display)
                    // Side by side every tile keeps the curve at the foot, so
                    // the curves of a row stand on one line.
                    Spacer(minLength: 0)
                    sparklineRow(display)
                } else {
                    // The anatomy of docs/ui-standards.md §21: heading, value,
                    // course, meta. The course follows the value directly, so
                    // the curves of a grid row stand at one height whatever
                    // the tiles carry below it.
                    sparklineRow(display)
                    metaLines(display)
                    if !display.isEmptyForDisplay, let targetBand {
                        RangeBandRow(band: targetBand)
                    }
                }
            }
            // Fills the height its grid row offers, so the tiles of a row
            // stand equally tall; alone in a column it keeps its own height.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spokenLabel(display)))
        .accessibilityHint(descriptor.supportsDrillDown
            ? Text(String(localized: "Double-tap to open detail view"))
            : Text(""))
        // Accessibility identifier for the walkthrough
        // XCUITest contract. The suffix encodes the sparkline-state directly
        // in the identifier (the children-combine on this element flattens
        // any nested identifier so we cannot use a separate per-row element)
        // so the assertion can grep e.g. `tile.bloodPressure.withChart` to
        // assert the BP tile is painting a chart, not just the value row.
        .accessibilityIdentifier(
            "tile.\(metric.kind.rawValue).\(sparklineValues.count >= 2 ? "withChart" : "noChart")"
        )
    }

    // MARK: - Meta lines

    /// What stands under the course: the context line ("Last measurement 3
    /// days ago", "No data yet") and the 7- and 30-day averages, each in the
    /// meta role of a tile. A tile with neither keeps one empty line, so a
    /// tile without a value is as tall as its neighbours.
    @ViewBuilder
    private func metaLines(_ display: MetricDisplay) -> some View {
        let showsAverages = !display.isEmptyForDisplay && hasAverages
        let contextLine = contextLine(display)
        if let contextLine {
            contextText(contextLine)
        }
        if showsAverages {
            averagesRow
        }
        deviationLineIfAny(display)
        if contextLine == nil, !showsAverages {
            Text(verbatim: " ")
                .hlText(.rowSubtitle)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    private func contextText(_ line: String) -> some View {
        Text(line)
            .hlText(.rowSubtitle)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("tile.\(metric.kind.rawValue).context")
    }

    /// The server's line for a tile whose mean sits outside its target
    /// range (`tiles.comparison[id].line`), worded and judged by the server.
    @ViewBuilder
    private func deviationLineIfAny(_ display: MetricDisplay) -> some View {
        if !display.isEmptyForDisplay, let line = deviation.line {
            deviationLine(line, color: deviation.lineBand?.color)
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        // C-1 (R1 Strategy C, Layer 2 "Content"): icon foreground is monochrome
        // at rest — `descriptor.tint` no longer paints tile chrome. Glyph +
        // title now route through the shared `HLMetricTileChrome` primitives (the
        // single tile-fragment code path); the polarity-aware `TrendChip` is the
        // trailing accessory.
        // The shared short form on the tile's one line; VoiceOver keeps the
        // full name (the combined label below).
        HLTileHeaderRow(icon: descriptor.sfSymbol, title: descriptor.shortTitleText) {
            TrendChip(trend: metric.dashboardTrend, mode: trendVerdicts.mode(for: metric))
        }
    }

    // MARK: - Value + unit

    /// Value and unit on one line; where the tile is too narrow for both
    /// (the accessibility sizes), the unit goes under the value instead of
    /// both shrinking into an ellipsis.
    @ViewBuilder
    private func valueRow(_ display: MetricDisplay) -> some View {
        if size == .row {
            // In the row every tile puts its unit small under the value, so
            // the values of a row share one baseline whatever their width.
            VStack(alignment: .leading, spacing: 0) {
                valueText(display)
                unitText
            }
        } else {
            wrappingValueRow(display)
        }
    }

    private func wrappingValueRow(_ display: MetricDisplay) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
                valueText(display)
                unitText
            }
            VStack(alignment: .leading, spacing: 0) {
                valueText(display)
                unitText
            }
        }
    }

    private func valueText(_ display: MetricDisplay) -> some View {
        Text(display.valueText)
            .hlText(.tileValue, status: display.isEmptyForDisplay ? HLText.tertiary : HLText.primary)
            // Digits roll on value update (mirrors
            // RecordCard). Routed through `.hlAnimation` so Reduce-Motion
            // disables the roll (env-gated, not just the native cross-fade).
            .contentTransition(.numericText())
            .hlAnimation(.snappy(duration: 0.25), value: display.valueText)
            .lineLimit(1)
            // 0.6 → 0.75: a 60% clamp at AX5 shrank the
            // headline value below the caption beside it, inverting
            // hierarchy. 0.75 sits at Apple's practical legibility floor.
            .minimumScaleFactor(0.75)
            // V0.5.4.3-HP3: XCUI hook so the walkthrough can read the
            // rendered value-string per kind (e.g. `tile.steps.value`)
            // and assert against day-cumulative output. The text node
            // sits inside `accessibilityElement(children: .combine)`,
            // but the inner element keeps its own identifier so the
            // XCUI tree resolves the per-row text leaf cleanly.
            .accessibilityIdentifier("tile.\(metric.kind.rawValue).value")
            // Shared-element source.
            // The destination `ChartDetailScreen.HeroStrip` applies the
            // same id inside the same namespace and the tile number
            // flies into the chart-detail hero on tap. `matchedNamespace`
            // is `nil` under reduce-motion → modifier resolves to the
            // identity branch + no implicit frame animation runs.
            .matchedTileGeometry(
                id: DashboardMatchedGeometryID.value(for: metric.kind),
                in: matchedNamespace
            )
    }

    private var unitText: some View {
        Text(metric.unitSuffix(units: unitPreferences))
            .hlText(.valueUnit)
            .lineLimit(1)
    }

    /// The figure as the tile prints it (``MetricDisplay``).
    var formattedValueText: String {
        display.valueText
    }

    /// Mirrors `MetricKindDescriptor.formattedPrimary` for the scalar
    /// formatters. Kept local to avoid recomputing through `DashboardMetric`
    /// when the value lands via `MetricDataState` instead of the summary
    /// endpoint.
    ///
    /// Every re-unitable family converts at display
    /// time via `unitPreferences`. Blood-pressure is handled in
    /// ``MetricDisplay`` so it never reaches here.
    ///
    /// v0.16 Build 7 / item 7.1 — `internal` (not `private`) so the
    /// `HLDashboardTile+SecondaryStats` extension formats the 7-/30-day
    /// averages through the identical unit-conversion path.
    func formatScalar(_ latest: Double) -> String {
        // `latest` is an unsanitized server / HK-direct scalar;
        // every `Int(...)` below traps on non-finite AND out-of-`Int.range`.
        // Reject non-finite at the gate; route each conversion through
        // `Int(safeServer:)` → em-dash on an unrepresentable value.
        guard latest.isFinite else { return "—" }
        // One central account-unit formatter; the identity branch
        // keeps the descriptor style (BP never reaches here, see above).
        return MetricValueFormatter.account(latest, kind: metric.kind, units: unitPreferences) { converted in
            MetricValueFormatter.styled(converted, style: descriptor.formatStyle)
        }
    }

    // MARK: - Sparkline

    private func sparklineRow(_ display: MetricDisplay) -> some View {
        // C-1 + C-6 + Theme-2.0: sparkline at-rest is monochrome
        // (`HLText.tertiary`) and pure `.line` (HLSparkline default per R2
        // §Primitive #3). The per-metric Dracula `descriptor.tint` is gone
        // entirely (T2-2 collapsed it to surfaceSecondary); chart-detail
        // emphasis is the only surviving per-series accent path.
        //
        // **V053-D2 universal sparkline.** When the summary's
        // `metric.sparkline` is empty (server omitted, or the layout-
        // synthesized placeholder), fall back to the unified `dataState`'s
        // samples. The store's `refreshMetricStates` hydrates the summary
        // sparkline async; this guard renders a chart immediately as soon
        // as ANY data path resolves the kind to `.ready`. No tile with
        // data should ever paint a blank sparkline.
        //
        // The single chart-row code path (36pt). `metric.kind`
        // routes it through the SAME `MetricChartContent` engine + `inkGraphite`
        // ink as the Insights page (per-metric vocabulary, not a grey line).
        HLTileSparkline(
            values: Self.drawnSparkline(sparklineValues, valueText: display.valueText, isEmpty: display.isEmptyForDisplay),
            kind: metric.kind
        )
    }

    /// The course the tile draws: none while the headline has no number. A
    /// course under "—" claims values the tile cannot name (beta-day, build
    /// 328: the BMI tile drew a curve beside "— kg/m²"); the hairline stays,
    /// so the tile keeps its height.
    nonisolated static func drawnSparkline(_ values: [Double], valueText: String, isEmpty: Bool) -> [Double] {
        isEmpty || valueText == "—" ? [] : values
    }

    /// Resolves the sparkline source: prefer the summary's pre-aggregated
    /// `metric.sparkline` whenever it carries enough points to render
    /// (`HLSparkline` requires ≥2 to draw a line — anything less collapses to
    /// the `emptyHairline` branch which reads visually as "no chart"). When
    /// the summary sparkline is too thin (server's `measurement_rollups` table
    /// shipped 0 or 1 daily buckets for low-frequency manual kinds), fall
    /// through to the unified-data-state samples — the same input
    /// `ChartDetailScreen` paints its chart from.
    ///
    /// **REG-11 root cause (v0.5.6, 5th BP+Puls+BodyFat attempt).** Pre-fix
    /// the gate was `if !metric.sparkline.isEmpty` — a server payload of
    /// `sparkline: [124]` (one daily bucket — the realistic shape for BP /
    /// Pulse / BodyFat manual entry accounts) passed the gate and was handed
    /// to `HLSparkline`, which collapsed it to the hairline placeholder. The
    /// tile then read as chartless even though `dataState` had a full
    /// `.ready(_, samples)` payload from the wide-page or series fallback.
    /// `ChartDetailScreen` loads from `/api/measurements/series` directly,
    /// which always returns the full per-sample series, so the detail kept
    /// rendering a chart correctly — producing the operator-reported "Tile
    /// leer, Detail voll" regression across v0.5.1, v0.5.5, v0.5.5.2, and
    /// v0.5.5.3.
    ///
    /// **Kind-aware projection.** The fallback path routes
    /// through `MetricSeriesProjection.project(_:kind:)` instead of mapping
    /// `\.value.primaryComponent` inline. For BP this drops unpaired-DIA
    /// artifacts (`MeasurementValue.bloodPressure(systolic: 0, _)`) whose
    /// zero systolic crushed the chart's y-domain to a 4 pt sliver at the
    /// very top of the tile. See `MetricSeriesProjection` type-doc for the
    /// forensic trail.
    var sparklineValues: [Double] {
        Self.resolveSparklineValues(
            summarySparkline: metric.sparkline,
            dataState: dataState,
            kind: metric.kind
        )
    }

    /// Pure resolution helper — exposed `nonisolated static` so unit tests
    /// can pin the precedence contract without spinning up a SwiftUI render
    /// pass.
    ///
    /// **REG-11 (v0.5.5.5, 5th attempt) — fall-through precedence.** Four
    /// prior fixes survived their unit tests but kept landing the same
    /// operator-reported "BP / Puls / Körperfett tile zeigt keinen Chart"
    /// regression because the store-hydration path was load-bearing — when
    /// it failed to enrich `summary.metrics[kind].sparkline` from `[N]` to
    /// `[N, …, M]` for any reason (timing race, missing summary entry,
    /// fan-out hadn't landed by the time the tile read the metric), the
    /// resolver was stuck handing `HLSparkline` a single-point series which
    /// collapses to the empty-hairline branch. The new contract pulls the
    /// resolution into the tile itself so the chart paints as soon as
    /// **either** source carries enough points — without depending on the
    /// store-side hydration happening first:
    ///
    /// 1. Project the unified `dataState` samples through the kind-aware
    ///    `MetricSeriesProjection` (drops BP unpaired-DIA artifacts, etc.).
    /// 2. If both `summarySparkline` and `projected` carry ≥2 points,
    ///    pick the one with more detail — server may have day-bucketed,
    ///    raw samples may carry more density. Either way more is better
    ///    signal at sparkline scale.
    /// 3. Otherwise prefer whichever one renders (`≥ 2` — the `HLSparkline`
    ///    chart-vs-hairline threshold).
    /// 4. If neither renders, return the summary sparkline as-is (hairline
    ///    is honest signal that the tile knows the latest value but has no
    ///    trend context yet).
    ///
    /// This eliminates the four-recurring "Tile leer, Detail voll" symptom
    /// because the tile no longer needs the store-side hydration to have
    /// committed before it can paint a chart — having the same samples
    /// `ChartDetailScreen` reads is sufficient.
    nonisolated static func resolveSparklineValues(
        summarySparkline: [Double],
        dataState: MetricDataState,
        kind: MetricKind
    ) -> [Double] {
        let projected: [Double] = if case let .ready(_, samples) = dataState {
            MetricSeriesProjection.project(samples, kind: kind)
        } else {
            []
        }
        let serverRenderable = summarySparkline.count >= 2
        let projectedRenderable = projected.count >= 2

        let result: [Double] = switch (serverRenderable, projectedRenderable) {
        case (true, true):
            // Both render — pick the path with more detail.
            projected.count > summarySparkline.count ? projected : summarySparkline
        case (true, false):
            summarySparkline
        case (false, true):
            projected
        case (false, false):
            // Neither renders — keep the summary's signal (HLSparkline
            // hairline branch). Empty array would render the same way; we
            // return the summary array so the value count in the
            // accessibility identifier reflects the server payload shape.
            summarySparkline
        }

        // **REG-11 forensic trail.** On-device Console logs whenever the
        // tile resolves to a non-renderable series — the operator can grep
        // `category == "ui"` while reproducing to see WHICH path failed.
        // Production-cheap: only fires when count < 2, which is exactly
        // the bug state.
        if result.count < 2 {
            let kindKey = kind.rawValue
            let summaryCount = summarySparkline.count
            let projectedCount = projected.count
            let readyFlag = dataState.hasValue
            // MetricKind key + counts + boolean — operator-grade.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.ui.debug(
                "REG-11 tile.\(kindKey, privacy: .public) sparkline thin (summary=\(summaryCount, privacy: .public) projected=\(projectedCount, privacy: .public) ready=\(readyFlag, privacy: .public))"
            )
        }
        return result
    }

    // MARK: - Accessibility

    func spokenLabel(_ display: MetricDisplay) -> String {
        let title = String(localized: descriptor.title)
        if display.isEmptyForDisplay {
            // Distinguish "no data ever" from "outside the queried window"
            // so VoiceOver users know whether to log a first reading or
            // simply broaden the range — same intent the visible tile
            // would convey if we surfaced a "letzte vor X Tagen" sublabel.
            if case let .empty(.outsideRange(latestAt)) = dataState {
                // F7 (PB5 review): clock-skewed manual entry / HK background-
                // delivery race can yield a future `latestAt` → "vor -2 Tagen".
                // Clamp at 0 so the spoken label always reads sensibly.
                let raw = Calendar.current.dateComponents([.day], from: latestAt, to: .now).day ?? 0
                let days = max(0, raw)
                return String(localized: "\(title): Last measurement \(days) days ago")
            }
            return String(localized: "\(title): No data yet")
        }
        let value = "\(display.valueText) \(metric.unitSuffix(units: unitPreferences))"
        let trendDesc = switch metric.dashboardTrend {
        case .up: String(localized: "Trend rising")
        case .down: String(localized: "Trend falling")
        case .flat: String(localized: "Trend stable")
        case .unknown: String(localized: "Trend unknown")
        }
        // The visible context line (the day of a total, "Last measurement X
        // days ago") is spoken too, in the row as well.
        // Build 7 / item 7.1 — fold the averages + target band into the spoken
        // label so VoiceOver hears the same secondary stats the sighted user
        // now reads on the tile.
        let stats = deviationSpokenClause + statsSpokenClause
        // The server's verdict is spoken where the arrow is coloured.
        let trend = trendDesc + metric.spokenVerdictSuffix(trendVerdicts)
        guard let contextLine = contextLine(display) else {
            return "\(title): \(value). \(trend).\(stats)"
        }
        return "\(title): \(value). \(trend). \(contextLine).\(stats)"
    }
}

// MARK: - Trend chip (polarity-aware, monochrome)

//
// Moved to `HLDashboardTile+TrendChip.swift` (v0.16 Build 7 / item 7.1 split)
// so the 7-/30-day-average additions kept this file under the `file_length`
// budget.

// MARK: - Previews

//
// Moved to `HLDashboardTile+Previews.swift` (AUD-2 H4 split) so the H4
// context-line memo additions kept the file under the `file_length` budget.
