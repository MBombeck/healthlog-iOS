import Foundation

/// App-only: it reads the Today tile rules (``DashboardStore``) and the chart
/// store's series mapping, which the widget and the core package do not carry.
extension MeasurementsRepository {
    /// The readings a Today tile falls back to when the wide page holds none
    /// of its kind: the series of the last `days` where the server has a
    /// series route, else the kind's own page, the read its metric page makes
    /// (RMSSD, ``DashboardStore/kindReadsOwnPage(_:)``).
    func tileFallbackReadings(kind: MetricKind, days: Int) async throws -> [Measurement] {
        guard DashboardStore.kindSupportsSeries(kind) else {
            return try await recent(kind: kind, limit: 400)
        }
        let series = try await series(kind: kind, days: days)
        return ChartDetailStore.measurementsFromSeriesPoints(series.points, kind: kind)
    }
}
