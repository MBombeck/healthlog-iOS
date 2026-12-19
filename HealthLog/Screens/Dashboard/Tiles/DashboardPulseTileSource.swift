import Foundation

/// Which heart-rate series the Dashboard pulse slot shows.
///
/// Mirrors the web dashboard (`src/app/page-client.tsx`, HealthLog v1.39.x:
/// `hasRestingHr = (summaries.RESTING_HEART_RATE?.count ?? 0) > 0`,
/// `pulseTileSummary = hasRestingHr ? rhr : p`, band only when `hasRestingHr`):
///
/// - **Resting data present** → the pulse slot shows the resting series. On iOS
///   that series already has its own tile (`.restingHeartRate`: title, headline,
///   sparkline, trend, 7d/30d from `RESTING_HEART_RATE`, and the resting band,
///   see ``MetricChartMath/bandTargetType(for:)``), so the slot renders THAT
///   tile, and the standalone resting tile is dropped so the same number does
///   not appear twice.
/// - **No resting data** (or the digest has not landed) → raw `PULSE`, which
///   never carries the resting band (HealthLog#584).
/// - **Server 1.51 and later** say it themselves: a pulse card with
///   `pulseMeasure: RESTING_HEART_RATE` already carries the resting series and
///   becomes the resting tile in the pulse slot (``PulseMeasureRule``, dev
///   #242), whether or not the digest has landed.
///
/// Pure, so the slot contract is unit-testable without a SwiftUI host.
enum DashboardPulseTileSource {
    /// One rendered tile: `layoutKind` is the layout row that owns the slot
    /// (order, visibility, pin), `metric` is what the tile shows.
    struct Slot: Equatable {
        let layoutKind: MetricKind
        let metric: DashboardMetric
    }

    /// The web's has-resting signal: the digest summaries carry at least one
    /// `RESTING_HEART_RATE` row. Only while the summaries are not there
    /// (the read is late or failed) the resting series' own read stands in:
    /// a `.ready` state means it holds readings, so the slot does not fall
    /// back to "Pulse" where the web says "Resting heart rate". Summaries
    /// that are there decide alone, as on the web.
    static func hasRestingData(_ digest: ComprehensiveDigest?, restingState: MetricDataState? = nil) -> Bool {
        guard let summaries = digest?.summaries else {
            if case .ready = restingState { return true }
            return false
        }
        return (summaries["RESTING_HEART_RATE"]?.count ?? 0) > 0
    }

    /// Resolves the slots for `metrics` (summary order, before layout sorting).
    ///
    /// - Parameter pulseTileVisible: the user's layout shows the pulse tile.
    ///   When hidden, nothing is swapped and the resting tile keeps its own slot.
    ///
    /// When the resting tile has not been synthesized yet the pulse slot stays
    /// raw heart rate (without a band) rather than showing an invented value.
    ///
    /// - Parameter hrvMeasure: the account's HRV measure
    ///   (``DashboardHRVTileSource/measure(family:rmssdState:blocked:)``). With
    ///   RMSSD the `hrv` slot shows the RMSSD tile; the RMSSD tile never gets a
    ///   slot of its own.
    static func slots(
        for metrics: [DashboardMetric],
        digest: ComprehensiveDigest?,
        restingState: MetricDataState? = nil,
        pulseTileVisible: Bool,
        hrvMeasure: MetricKind = .hrv
    ) -> [Slot] {
        let pulseSlots = pulseSlots(
            for: metrics,
            digest: digest,
            restingState: restingState,
            pulseTileVisible: pulseTileVisible
        )
        let rmssd = metrics.first { $0.kind == .hrvRMSSD }
        return pulseSlots.compactMap { slot in
            switch slot.metric.kind {
            case .hrv where hrvMeasure == .hrvRMSSD: rmssd.map { Slot(layoutKind: .hrv, metric: $0) }
            case .hrvRMSSD: nil
            default: slot
            }
        }
    }

    private static func pulseSlots(
        for metrics: [DashboardMetric],
        digest: ComprehensiveDigest?,
        restingState: MetricDataState?,
        pulseTileVisible: Bool
    ) -> [Slot] {
        let identity = metrics.map { Slot(layoutKind: $0.kind, metric: $0) }
        // #242 (server 1.51): the server filled the pulse card with the
        // resting heart rate and said so. That card is the resting tile, with
        // the web tile's own figure; the synthesized resting tile steps aside
        // so the number appears once.
        if pulseTileVisible,
           let card = metrics.first(where: { $0.kind == .pulse }),
           PulseMeasureRule.shownKind(of: card) == .restingHeartRate
        {
            return metrics.compactMap { metric in
                switch metric.kind {
                case .pulse: Slot(layoutKind: .pulse, metric: PulseMeasureRule.tile(for: metric))
                case .restingHeartRate: nil
                default: Slot(layoutKind: metric.kind, metric: metric)
                }
            }
        }
        guard pulseTileVisible,
              hasRestingData(digest, restingState: restingState),
              metrics.contains(where: { $0.kind == .pulse }),
              let resting = metrics.first(where: { $0.kind == .restingHeartRate }) else { return identity }
        return metrics.compactMap { metric in
            switch metric.kind {
            case .pulse: Slot(layoutKind: .pulse, metric: resting)
            case .restingHeartRate: nil
            default: Slot(layoutKind: metric.kind, metric: metric)
            }
        }
    }

    /// The layout rows whose tiles need a `DashboardMetric` (placeholder until
    /// the series lands): every tile-visible metric row, plus the resting row
    /// whenever the pulse tile is visible, because the pulse slot shows the
    /// resting series on accounts that have one. A hidden resting row added this
    /// way still never gets its own slot (layout visibility drops it). The same
    /// holds for RMSSD beside a visible HRV tile.
    static func tileRows(in layout: DashboardWidgetLayout) -> [(kind: MetricKind, order: Int)] {
        var rows: [(kind: MetricKind, order: Int)] = layout.widgets.compactMap { widget in
            guard widget.effectiveTileVisible, let kind = DashboardWidgetId.metricKind(forId: widget.id) else { return nil }
            return (kind, widget.order)
        }
        if rows.contains(where: { $0.kind == .pulse }), !rows.contains(where: { $0.kind == .restingHeartRate }) {
            let order = layout.widgets.first { DashboardWidgetId.metricKind(forId: $0.id) == .restingHeartRate }?.order
            rows.append((.restingHeartRate, order ?? Int.max))
        }
        // The HRV slot shows RMSSD on an account that has any (#2013), so a
        // visible HRV tile needs the RMSSD tile too. It has no layout row and
        // never gets a slot of its own.
        if let hrv = rows.first(where: { $0.kind == .hrv }) {
            rows.append((.hrvRMSSD, hrv.order))
        }
        return rows
    }
}
