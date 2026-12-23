import Foundation
import Observation

/// Owns the state of a single chart-detail screen — range selection, source
/// filter, the loaded series for that combination, and server-fetched findings.
///
/// **Lifecycle:** one instance per opened detail screen. `ChartDetailScreen.task(id:)`
/// re-runs `load()` when `queryKey` changes, which moves whenever the user changes
/// range / source filter. Cancellation: any in-flight load is replaced by the
/// newer one (a faster picker change wins).
@MainActor
@Observable
public final class ChartDetailStore {
    // MARK: - Range

    /// Period selector for the detail chart — mirrors Apple Health's
    /// single-letter T/W/M/6M/Y vocabulary (STANDARDS §8) so the muscle memory
    /// carries over for users who switch between the two surfaces. The DE
    /// catalogue supplies "J" for the EN-source "Y" key.
    ///
    /// Raw int = window size in days, drives `MeasurementsRepository.series`
    /// directly. The "Tag" case is a 1-day window for at-a-glance current-day
    /// readings (today + cursor through the day) — useful for glucose / BP
    /// spot-readings where the user wants to see today's variation, not
    /// monthly aggregate.
    public enum Range: Int, CaseIterable, Identifiable, Sendable {
        case day = 1
        case week = 7
        case month = 30
        case sixMonths = 180
        case year = 365
        /// v0.7.0 W-STEPS Layer 4 — "alle Daten". `rawValue` doubles as the
        /// `series(days:)` window. W-SERVER-SYNC (server v1.5.5): the server
        /// raised its `days` cap to 3650, so this now carries the real
        /// all-time span to the wire — `MeasurementsRepository.serverDaysCap`
        /// equals this value, so the clamp is a no-op for `.all`.
        case all = 3650

        public var id: Int {
            rawValue
        }

        /// Short Apple-Health-style label for segmented control rendering.
        public var label: String {
            switch self {
            // "T" was German in English too; Apple Health says "D".
            case .day: String(localized: "range.label.day", defaultValue: "T")
            case .week: "W"
            case .month: "M"
            case .sixMonths: "6M"
            case .year: String(localized: "range.label.year", defaultValue: "Y")
            case .all: String(localized: "All")
            }
        }

        public var accessibilityLabel: String {
            switch self {
            case .day: String(localized: "Day")
            case .week: String(localized: "Week")
            case .month: String(localized: "Month")
            case .sixMonths: String(localized: "6 months")
            case .year: String(localized: "Year")
            case .all: String(localized: "All data")
            }
        }
    }

    // MARK: - Inputs

    public let kind: MetricKind
    public var range: Range = .month {
        didSet { if range != oldValue { _queryKeyVersion += 1 } }
    }

    /// Optional server-source filter. `nil` = "show all sources".
    public var sourceFilter: MeasurementSource? {
        didSet { if sourceFilter != oldValue { _queryKeyVersion += 1 } }
    }

    /// Y-axis scaling mode for the detail chart. Default linear — log mode is
    /// useful for wide-dynamic-range metrics (glucose post-meal spikes,
    /// steps) where linear hides everyday detail under the peaks. The
    /// segmented toggle lives in the chart toolbar; UI-only, no re-fetch.
    public var useLogScale: Bool = false
    /// The blood pressure chart card narrowed to one part of the day (`+PartOfDay`).
    public internal(set) var partOfDayChart = PartOfDayChart()

    // MARK: - Outputs

    public internal(set) var series: MeasurementSeries?
    /// AI-Befund envelope for this metric (server `/api/insights/{metric}-status`).
    /// `nil` = no endpoint for this metric kind, the endpoint 404'd, OR
    /// the user has not granted AI-consent (in which case
    /// ``findingsConsentClosed`` is true and the UI surfaces a CTA).
    public internal(set) var findings: MetricStatusDTO?
    /// True when the most recent `load()` skipped the Befunde fetch because
    /// the AI-consent gate is closed. Drives a dedicated UI state
    /// in `FindingsList` — distinguishes "user hasn't consented" from
    /// "server returned empty findings". Mirrors the consent-gate surfacing
    /// on the Insights tab.
    public internal(set) var findingsConsentClosed: Bool = false
    /// Per-metric ``MetricSummary`` from the
    /// comprehensive digest (`/api/insights/comprehensive`). Carries the
    /// 7/30/90-day regression slopes + the `avg30LastYear` baseline that the
    /// HeroStrip surfaces as trend chips + a "vor 1 Jahr" delta row. `nil`
    /// until the best-effort fetch lands, or when the metric has no
    /// comprehensive summary (walking-* / BMI / sleep / steps). A failed
    /// fetch leaves it `nil` — the hero simply renders without decoration.
    public internal(set) var metricSummary: MetricSummary?
    /// **#176 (v1.48)** — the server's comparison of this window with the
    /// previous one (`/api/analytics/range`), the rule behind the dashboard
    /// card's arrow. Keyed by the window it was read for, so a range switch
    /// never shows the previous range's change (``rangeChange``).
    public internal(set) var rangeTrend: (windowDays: Int, value: AnalyticsRangeTrend)?
    public internal(set) var isLoading: Bool = false
    public internal(set) var error: HLError?
    /// Unified `MetricDataState` derived from the same `recent(kind:)` page
    /// the drill-down `MeasurementListScreen` consumes — so the chart's
    /// "X Einträge im Zeitraum" subtitle matches the actual list page row
    /// count and the chart-card / hero / drill-down empty
    /// predicates can never disagree (PA4 #2–#5).
    public internal(set) var dataState: MetricDataState = .unknown
    /// In-range, post-filter measurements for the current `(kind, range,
    /// sourceFilter)` triple — same set the drill-down list would render
    /// if the user tapped through right now. Held alongside `series` so
    /// the subtitle ("X Einträge") + drill-down stay in lockstep.
    public internal(set) var recentInRange: [Measurement] = []
    /// The page limit when the last `recent(kind:)` page was full and ended
    /// inside the range, else `nil` (``rawChartCapLimit``).
    var recentPageCapLimit: Int?

    /// The TRUE most-recent raw measurement for `(kind,
    /// sourceFilter)`, **independent of the selected range**. Captured from the
    /// full unfiltered `recent(kind:)` page (max by `recordedAt`, respecting the
    /// active source filter only), NOT the range-aggregated `displaySeries`.
    ///
    /// **Why.** The HeroStrip's "Letzte Messung" headline + timestamp must
    /// always be the real latest reading. Previously it read
    /// `displaySeries?.points.last`, which in Year/Month view is a daily/weekly
    /// BUCKET AVERAGE anchored at midnight — so switching the bottom range made
    /// "Letzte Messung" jump (Puls: Year "81,2 · Fri 00:00" vs Month "79 · Fri
    /// 14:41"). The trend slopes / delta stay on the range series; only the
    /// "Letzte Messung" value+time now read this range-independent raw reading.
    public internal(set) var latestRawMeasurement: Measurement?

    /// Whether ``latestRawMeasurement`` was rebuilt from the series points
    /// (the measurements page failed), so a glucose value is already in the
    /// series' unit. A row from the measurements page is canonical mg/dL.
    var latestRawIsInSeriesUnit = false

    /// Per-source provenance for the current range — computed iOS-side from
    /// `MeasurementsRepository.recent(kind:)` since `/api/measurements/series`
    /// does NOT emit per-point `source` today.
    ///
    /// **Why iOS-side:** the chart-detail screen pulls a measurements page
    /// for the drill-down list anyway, so the round trip is shared. Once
    /// the server exposes per-point provenance (or a `bySource` summary on
    /// the series endpoint), this becomes a fallback for offline.
    ///
    /// Ordered descending by count — chip strip renders dominant source
    /// first. Sorted secondary by source.rawValue for stable ordering when
    /// counts tie.
    public internal(set) var sourceCountsForRange: [SourceCount] = []

    /// Plain-old-data summary of one provenance source's contribution to the
    /// visible range. Used by the SourcesChipStrip.
    public struct SourceCount: Sendable, Equatable, Identifiable {
        public let source: MeasurementSource
        public let count: Int
        public let latest: Date?

        public var id: String {
            source.rawValue
        }

        public init(source: MeasurementSource, count: Int, latest: Date?) {
            self.source = source
            self.count = count
            self.latest = latest
        }
    }

    /// Driver for `task(id:)` — bumped whenever any input that requires a re-fetch changes.
    public var queryKey: String {
        "\(kind.rawValue)-\(range.rawValue)-\(sourceFilter?.rawValue ?? "all")-v\(_queryKeyVersion)"
    }

    // MARK: - Dependencies

    let measurementsRepo: MeasurementsRepository
    let insightsRepo: MetricInsightsRepository
    /// Resolver for the BCP-47 language tag. Sync + Sendable so it can be
    /// captured into a `Task` without strict-concurrency complaints.
    let resolveLocale: @Sendable () -> String
    /// Optional consent gate. When non-nil and closed, the
    /// Befunde fetch is skipped at the store layer AND the
    /// ``findingsConsentClosed`` flag flips so `FindingsList` can render
    /// the consent-required CTA instead of the generic "empty" state.
    /// Default `nil` keeps unit tests building (gate-not-wired ⇒ legacy
    /// behaviour: hit the repo, which has its own gate when production-wired).
    let consentGate: (@MainActor () -> Bool)?
    /// Optional pre-load hook fired BEFORE the server
    /// `series` + `recent` fan-out. The dashboard wires it to the HK
    /// daily-stats refresh for cumulative kinds (Steps + future sum-per-
    /// day metrics) so the chart never paints a stale day-total. `nil`
    /// keeps existing call sites + unit tests building unchanged.
    let preLoadHook: (@Sendable () async -> Void)?
    /// Closure that resolves today's
    /// HK-direct step total. Honored only for `kind == .steps`. The chart-
    /// detail screen uses this to swap the today series-point value (which
    /// reads from the frozen server `stats:` row for the rest of the day)
    /// for the live HK number. `nil` keeps existing call sites + unit
    /// tests building unchanged.
    private let liveTodayStepsProvider: (@MainActor () -> Double?)?
    /// User height (cm) from the server profile, for the derived
    /// `.bmi` series (BMI = weight_kg / height_m²). `nil` keeps existing call
    /// sites + tests building unchanged; without it the `.bmi` page falls back to
    /// the prior (empty) behaviour rather than mis-charting.
    let heightCmProvider: (@MainActor () -> Double?)?
    /// HealthLog#1976 — the server's latest BMI for the `.bmi` hero, read live
    /// (``serverBMILatest(targets:summary:)``); nothing yet ⇒ the derived point.
    let serverBMIProvider: (@MainActor () -> ServerLatestReading?)?
    var loadTask: Task<Void, Never>?
    /// Bumped by every `load()`. Only the load holding the current
    /// value may clear `isLoading`: a load cancelled by a newer one unwinds
    /// after the newer one has set the flag, and clearing it there ended the
    /// spinner while the newer request was still on the wire, so the chart
    /// card fell through to „Noch keine Daten" on a merely slow network.
    @ObservationIgnored var loadGeneration: Int = 0
    private var _queryKeyVersion: Int = 0

    /// Cancels the running load and opens the generation the new
    /// load owns (see ``loadGeneration``).
    func supersedeLoad() -> Int {
        loadTask?.cancel()
        loadGeneration &+= 1
        return loadGeneration
    }

    /// A read that failed without any evidence of emptiness is a
    /// failed load, surfaced like the series failure, so the chart card shows
    /// the error face instead of an empty history. A cancelled load reports
    /// nothing; its successor owns the outcome.
    func recordLoadFailure(_ failure: Error) {
        guard !Task.isCancelled else { return }
        error = (failure as? HLError) ?? .unknown(String(describing: failure))
    }

    /// The empty settle after a failed measurements page with no
    /// usable series. An empty series is evidence of „no rows"; a kind without
    /// a series has none, so there the failed page is a failed load.
    func settleEmptyAfterFailedPage(_ failure: Error) {
        dataState = .empty(reason: .noData)
        if series == nil { recordLoadFailure(failure) }
    }

    public init(
        kind: MetricKind,
        measurementsRepo: MeasurementsRepository,
        insightsRepo: MetricInsightsRepository,
        resolveLocale: @escaping @Sendable () -> String = {
            AppLanguage.current.serverCode
        },
        consentGate: (@MainActor () -> Bool)? = nil,
        preLoadHook: (@Sendable () async -> Void)? = nil,
        liveTodayStepsProvider: (@MainActor () -> Double?)? = nil,
        heightCmProvider: (@MainActor () -> Double?)? = nil,
        serverBMIProvider: (@MainActor () -> ServerLatestReading?)? = nil
    ) {
        self.kind = kind
        self.measurementsRepo = measurementsRepo
        self.insightsRepo = insightsRepo
        self.resolveLocale = resolveLocale
        self.consentGate = consentGate
        self.preLoadHook = preLoadHook
        self.liveTodayStepsProvider = liveTodayStepsProvider
        self.heightCmProvider = heightCmProvider
        self.serverBMIProvider = serverBMIProvider
    }

    /// Resolved current HK-direct today step
    /// total, or `nil` when the provider returns no value (non-steps kind,
    /// no HK permission, no provider wired). The chart-detail HeroStrip +
    /// ChartCard read this to swap today's bar value out from under the
    /// frozen server snapshot.
    public var liveTodayStepCount: Double? {
        guard kind == .steps else { return nil }
        return liveTodayStepsProvider?()
    }

    // MARK: - Convenience derived state

    /// Display-side overlay of `series` that
    /// swaps today's bar value out for the HK-direct step total whenever
    /// the live store has a number. `series` itself stays untouched (it's
    /// the wire payload from the server, used by other consumers like
    /// stats / median computation). Only the chart-detail today-bar +
    /// hero reads this overlay. For non-cumulative kinds + non-steps it's
    /// the unmodified `series`.
    public var displaySeries: MeasurementSeries? {
        guard let series else { return nil }
        guard kind == .steps, let liveValue = liveTodayStepCount else { return series }
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: .now)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return series }
        let patched = Self.replacingTodayValue(
            in: series.points,
            liveValue: liveValue,
            dayStart: dayStart,
            dayEnd: dayEnd
        )
        // Preserve the server-resolved unit through the today-patch
        // (#135: and the server's verdict and reference lines).
        return series.replacing(points: patched)
    }

    /// Display unit label: the server-resolved series `unit`
    /// (v1.16.16 unit-at-source, e.g. glucose `mg/dL` | `mmol/L`) when present,
    /// else the per-`MetricKind` default. The `points`/`stats` are already
    /// converted server-side, so iOS renders this label as-is and never
    /// re-converts. == `kind.unit` for kinds the server doesn't unit-stamp.
    public var displayUnit: String {
        series?.resolvedUnit(for: kind) ?? kind.unit
    }

    /// Unit-aware display label for the chart surfaces.
    ///
    /// The series endpoint converts glucose AT SOURCE (server v1.16.16) but
    /// leaves weight + blood-pressure CANONICAL (kg / mmHg) on the wire. So the
    /// chart hero/stats/callout must flip the LABEL to the user's chosen unit
    /// for weight + BP (the values are converted on-device via
    /// `MetricValueFormatter`), while glucose keeps the server-resolved
    /// `displayUnit` (already the user's unit, value already converted). Every
    /// other kind has no re-unitable family → server label / canonical default.
    public func displayUnit(units: UnitPreferences) -> String {
        // Every client-converted family (mass, BP, temperature,
        // waist, distance, speed) flips to the account's label; glucose keeps
        // the server-resolved series unit, the identity branch the server label.
        guard kind.unitFamily != .glucose, let suffix = units.transform(for: kind).suffix else {
            return displayUnit
        }
        return suffix
    }

    /// Converts a SERIES-derived delta (e.g. `deltaVsPriorWindow`) into
    /// the user's unit. The kg→lb / mmHg→kPa / mg/dL→mmol/L conversions are all
    /// purely multiplicative (no offset), so a difference converts with the same
    /// factor as a level. Glucose series points are ALREADY server-converted, so
    /// a glucose delta is already in the user's unit → passthrough.
    public func convertDelta(_ delta: Double, units: UnitPreferences) -> Double {
        // Series glucose is pre-converted; everything else converts by the
        // factor alone (#115 P2 — a 1 °C change is a 1.8 °F change, never
        // 33.8 °F, so the affine offset must not apply to a delta).
        kind.unitFamily == .glucose ? delta : units.displayDelta(delta, kind: kind)
    }

    /// A range change in the account's unit: a window comparison from server
    /// 1.49.0 is already there and passes as sent; every other change
    /// converts like a series delta.
    public func displayDelta(of change: RangeChange, units: UnitPreferences) -> Double {
        change.inAccountUnit ? change.delta : convertDelta(change.delta, units: units)
    }

    /// The unit beside a change: the one the server sent with it (1.49.0,
    /// shown as sent, never derived from the preferences), else the page's.
    public func displayUnit(of change: RangeChange, units: UnitPreferences) -> String {
        if change.inAccountUnit, let unit = change.unit { return unit }
        return displayUnit(units: units)
    }

    /// A SERIES value (a plotted point, a Min/Ø/Max stat) in the
    /// account's unit. Series glucose is already converted by the server and
    /// passes through; every other family converts from canonical SI.
    public func convertSeriesValue(_ value: Double, units: UnitPreferences) -> Double {
        kind.unitFamily == .glucose ? value : units.displayValue(value, kind: kind)
    }

    /// The chart points in the account's unit, for the plot, the
    /// y-axis and the audio-graph descriptor. Before this the plot drew kg on
    /// an axis labelled with the series' "kg" under a hero that said "lb", and
    /// temperatures/waists never converted at all.
    /// The series the chart's audio graph describes, in the same
    /// unit as the plot: the converted points plus the server's stats (or the
    /// on-device fallback stats) converted alongside them.
    public func accessibilitySeries(units: UnitPreferences) -> MeasurementSeries {
        let plotted = plotPoints(units: units)
        guard let stats = displaySeries?.stats else {
            return MeasurementSeries(kind: kind, points: plotted, stats: MetricChartMath.statsFor(plotted))
        }
        let converted = SeriesStats(
            mean: convertSeriesValue(stats.mean, units: units),
            min: convertSeriesValue(stats.min, units: units),
            max: convertSeriesValue(stats.max, units: units),
            stdDev: kind.unitFamily == .glucose ? stats.stdDev : units.displayDelta(stats.stdDev, kind: kind),
            count: stats.count
        )
        return MeasurementSeries(kind: kind, points: plotted, stats: converted)
    }

    public func plotPoints(units: UnitPreferences) -> [SeriesPoint] {
        plotPoints(chartPoints, units: units)
    }

    /// ``plotPoints(units:)`` for an explicit point list (the fullscreen cover
    /// plots `displaySeries.points`).
    public func plotPoints(_ points: [SeriesPoint], units: UnitPreferences) -> [SeriesPoint] {
        guard kind.unitFamily != nil, kind.unitFamily != .glucose else { return points }
        return points.map { point in
            SeriesPoint(
                id: point.id,
                at: point.at,
                value: convertSeriesValue(point.value, units: units),
                secondary: point.secondary.map { convertSeriesValue($0, units: units) }
            )
        }
    }

    /// **The units THIS chart renders in.** The settings units, with the
    /// glucose unit pinned to the one the server converted the series into
    /// (`series.unit`). The series is already in that unit, so the hero, the
    /// scrub callout and every summary figure on the screen follow it. Before
    /// this the summary converted with the device pick while the series came
    /// in the account's unit, and one screen showed mg/dL and mmol/L side by
    /// side. Anything that is not a glucose series, or a series without a
    /// recognisable unit (older server), keeps the settings units.
    public func effectiveUnits(_ units: UnitPreferences) -> UnitPreferences {
        guard kind.unitFamily == .glucose, let seriesUnit = GlucoseUnit(serverToken: series?.unit) else {
            return units
        }
        var pinned = units
        pinned.glucose = seriesUnit
        return pinned
    }

    /// Converts a SUMMARY-derived canonical value (e.g. the
    /// `avg30LastYear` baseline + its delta) into the user's unit. UNLIKE the
    /// series, the analytics summary is canonical for EVERY family (including
    /// glucose), so glucose converts here too. Multiplicative → safe for both
    /// levels and deltas. The matching label is ``displayUnit(units:)`` for
    /// weight/BP and the glucose suffix for glucose.
    public func convertSummaryValue(_ value: Double, units: UnitPreferences) -> Double {
        let units = effectiveUnits(units)
        return units.displayValue(value, kind: kind)
    }

    /// The unit label for SUMMARY-derived values (year-over-year). For
    /// glucose the summary is canonical, so the label is the user's glucose
    /// suffix (`displayUnit` would echo the SERIES unit which is correct here
    /// too, but resolve explicitly for clarity).
    public func summaryDisplayUnit(units: UnitPreferences) -> String {
        let units = effectiveUnits(units)
        return units.transform(for: kind).suffix ?? displayUnit
    }

    /// Chart-render points with a `recentInRange` fallback. For the
    /// kinds whose server `/api/measurements/series` endpoint isn't wired
    /// (`kindSupportsSeries == false`: walking speed / step length etc.),
    /// `displaySeries` is forced `nil`, so the chart card used to always
    /// collapse to the "insufficient data" state even though the drill-down
    /// list (fed from `recentInRange`) showed N entries. When `displaySeries`
    /// is present we use its points unchanged; otherwise we synthesize
    /// `SeriesPoint`s from `recentInRange` (chronological) so the chart paints
    /// from the same rows the list shows. Behaviour for series-backed kinds is
    /// unchanged because `displaySeries` is non-nil for those.
    public var chartPoints: [SeriesPoint] {
        Self.chartPoints(series: displaySeries, recent: recentInRange)
    }

    /// Most recent point in the visible series, if any. Drives the hero strip.
    /// Reads from `displaySeries` so the
    /// HeroStrip's primary number reflects the HK-direct step total when
    /// available.
    ///
    /// For every kind EXCEPT `.steps`, the "Letzte Messung"
    /// headline is now the true latest RAW reading (`latestRawMeasurement`),
    /// range-independent, so it no longer jumps to a bucket-average-at-midnight
    /// when the bottom range switches to Month/Year. `.steps` keeps the
    /// `displaySeries` path so the HK-direct cumulative day total still wins.
    public var latestPoint: SeriesPoint? {
        if kind == .bmi, let server = Self.bmiLatestPoint(server: serverBMIProvider?(), derived: latestRawMeasurement) {
            return server
        }
        if kind != .steps, let m = latestRawMeasurement {
            let point = m.asLatestSeriesPoint
            return latestRawIsInSeriesUnit ? point : Self.inSeriesUnit(point, kind: kind, seriesUnit: series?.unit)
        }
        return displaySeries?.points.last
    }

    /// A canonical reading in the unit the page's series arrived in. Glucose
    /// is the one family the server converts on the series (mmol/L accounts
    /// get mmol/L points), and the hero, the status card and the chart read
    /// the latest point in that unit; a raw row is canonical mg/dL, so 99
    /// mg/dL read "99 mmol/L" before. Every other family passes through.
    nonisolated static func inSeriesUnit(_ point: SeriesPoint, kind: MetricKind, seriesUnit: String?) -> SeriesPoint {
        guard kind.unitFamily == .glucose, let unit = GlucoseUnit(serverToken: seriesUnit), unit != .mgdL else {
            return point
        }
        var units = UnitPreferences.standard
        units.glucose = unit
        return SeriesPoint(
            id: point.id,
            at: point.at,
            value: units.displayValue(point.value, kind: kind),
            secondary: point.secondary
        )
    }

    /// Delta of the latest point against the average of the prior window.
    /// Returns `nil` when there's not enough data to compute meaningfully.
    /// 1.5 VERDICTS — only the fallback for servers before v1.43; the hero
    /// reads ``rangeChange``.
    public var deltaVsPriorWindow: Double? {
        Self.priorHalfDelta(series?.points ?? [])
    }

    /// Stats are server-computed — we just expose them. 1.5: a kind without a
    /// server series (skin temperature, walking speed) draws its chart from
    /// the raw readings (``chartPoints``); its min / mean / max come from the
    /// same drawn points, as the audio graph's already do, so the row under
    /// the chart no longer vanishes while the chart shows data.
    public var stats: SeriesStats? {
        // M8 — per day over the full series, as the web's stat strip.
        if let day = series?.dayStats?.primary { return day.seriesStats }
        if let series { return series.stats }
        let points = chartPoints
        return points.isEmpty ? nil : MetricChartMath.statsFor(points)
    }

    /// BP-only: aggregate stats over the diastolic peer (`SeriesPoint.secondary`).
    ///
    /// The server's `SeriesStats` covers the PRIMARY component only (systolic for
    /// blood pressure); the diastolic value lives per-point as
    /// `SeriesPoint.secondary` and is never aggregated server-side. We fold it
    /// on-device from the same rendered series so the BP page can show a second
    /// min/max/mean/median row for diastolic alongside the systolic one.
    public var diastolicStats: SeriesStats? {
        guard kind == .bloodPressure else { return nil }
        if let day = series?.dayStats?.secondary { return day.seriesStats }
        let dia = series?.points.compactMap(\.secondary) ?? []
        guard let min = dia.min(), let max = dia.max() else { return nil }
        let mean = dia.reduce(0, +) / Double(dia.count)
        // stdDev is not surfaced by `StatsRow`; pass 0 (the row reads min/mean/max/median).
        return SeriesStats(mean: mean, min: min, max: max, stdDev: 0, count: dia.count)
    }

    /// BP-only: median over the diastolic peer (`SeriesPoint.secondary`),
    /// computed on-device with the same helper as the systolic `median`.
    public var diastolicMedian: Double? {
        guard kind == .bloodPressure else { return nil }
        if let day = series?.dayStats?.secondary { return day.median }
        return Self.median(of: series?.points.compactMap(\.secondary) ?? [])
    }

    /// Locally-computed median over the visible series.
    ///
    /// The server's `SeriesStats` doesn't carry a median field (only mean / min
    /// / max / stdDev), but the median is the more honest "typical" value when
    /// a series has outliers — Apple Health surfaces it in its detail views
    /// for exactly that reason. We compute it on-device from `series.points`
    /// for the rendered window (cheap: ≤ 365 points * one sort).
    public var median: Double? {
        if let day = series?.dayStats?.primary { return day.median }
        return Self.median(of: (series?.points ?? chartPoints).map(\.value))
    }

    /// Pure median helper — public so tests can pin the math against
    /// odd/even-count + outlier-resistance corner cases without spinning up
    /// the live store + repos. Mirrors the same algorithm used internally:
    /// sort + middle (or average of two middle values for even counts).
    ///
    /// `nonisolated` so unit tests can call it off the main actor; the
    /// computation is pure (no shared state, no `Self` reads).
    public nonisolated static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    // `sourceBreakdown` (always-empty placeholder) was removed in v0.4.1 —
    // the chip strip now binds to `sourceCountsForRange`, computed iOS-side
    // from `MeasurementsRepository.recent(kind:)` until the server adds
    // per-point provenance on `/api/measurements/series`.
}

/// Adopt the canonical `HLRangePicker` so the detail chart's period
/// control is the same primitive every other chart uses.
extension ChartDetailStore.Range: HLRangeOption {
    var rangeAccessibilityLabel: String {
        accessibilityLabel
    }
}

// MARK: - Latest-raw helper

private extension Measurement {
    /// Projects this raw measurement to the `SeriesPoint` shape the
    /// HeroStrip "Letzte Messung" headline consumes, carrying the BP diastolic
    /// peer as `secondary`. Lives in an extension so it doesn't count toward the
    /// store's `type_body_length`.
    var asLatestSeriesPoint: SeriesPoint {
        let secondary: Double? = {
            if case let .bloodPressure(_, diastolic) = value { return diastolic }
            return nil
        }()
        return SeriesPoint(
            id: id,
            at: recordedAt,
            value: value.primaryComponent,
            secondary: secondary
        )
    }
}

// MARK: - Cross-source non-summing overlay core

extension ChartDetailStore {
    /// Pure core of ``displaySeries``. The HK-direct
    /// live value **replaces** today's server datapoint; it is never *added*
    /// to it. This is the iOS half of the cross-source non-summing contract
    /// (the server half is the per-day source-priority ladder pick): when two
    /// providers cover the same day, exactly one value wins — totals must not
    /// inflate. Extracted static so a unit test can pin the replace-not-add
    /// semantics without booting the repo/HK stack.
    static func replacingTodayValue(
        in points: [SeriesPoint],
        liveValue: Double,
        dayStart: Date,
        dayEnd: Date
    ) -> [SeriesPoint] {
        points.map { point in
            guard point.at >= dayStart, point.at < dayEnd else { return point }
            return SeriesPoint(
                id: point.id,
                at: point.at,
                value: liveValue,
                secondary: point.secondary
            )
        }
    }
}
