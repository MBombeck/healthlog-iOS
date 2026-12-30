import SwiftUI

/// Server 1.50.0 (#200): the medication, illness and cycle marks on the
/// metric chart, read from `GET /api/insights/context`.
///
/// The same five charts the web marks (blood pressure, resting pulse, HRV,
/// weight, sleep duration), and only against a server that lists
/// ``ServerFeatureKey/chartContext``: against 1.49 the page never asks and
/// the chart draws as before. The page reads the whole record once each time
/// it appears (and on a pull), as the web does once per page; a failed or
/// refused read draws no marks rather than an error, the chart stands on its
/// own.
extension InsightsMetricScreen {
    /// Whether the page draws context marks: one of the web's five charts on
    /// a server with the route.
    nonisolated static func drawsChartContext(kind: MetricKind, featureKeys: String?) -> Bool {
        guard ServerFeatureKeys.isOpen(.chartContext, in: featureKeys) else { return false }
        switch kind {
        case .bloodPressure, .restingHeartRate, .hrv, .weight, .sleep:
            return true
        default:
            return false
        }
    }

    /// The marks the chart draws: the server's, on the blood pressure page
    /// also the days of a hypertension notification from the watch.
    var drawnChartContext: ChartContext? {
        guard kind == .bloodPressure, let events = rhythmEventsStore?.events else { return chartContext }
        return ChartContext.adding(hypertensionNoticesFrom: events, to: chartContext)
    }

    /// Reads the marks, or clears them when the page draws none. Returns
    /// whether the read arrived (``LoadFreshness``).
    @discardableResult
    func loadChartContext() async -> Bool {
        guard Self.drawsChartContext(kind: kind, featureKeys: serverFeatureKeys),
              let api = appContainer?.api else
        {
            chartContext = nil
            return true
        }
        do {
            chartContext = try await ChartContextRepository(api: api).fetch()
            return true
        } catch is CancellationError {
            // The page went away mid-read; what it had stays.
            return false
        } catch {
            chartContext = nil
            return LoadFreshness.arrived(despite: error)
        }
    }
}

/// The `.task` key: the metric and whether the server offers the route, so
/// the marks appear as soon as the foreground version probe lands.
struct ChartContextLoadKey: Equatable {
    let kind: MetricKind
    let open: Bool
}
