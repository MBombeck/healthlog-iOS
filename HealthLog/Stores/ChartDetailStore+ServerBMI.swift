import Foundation

/// HealthLog#1976 — the BMI page's "Last measurement" is the server's BMI,
/// the reading the Home card shows, not a value the page computes itself.
extension ChartDetailStore {
    /// A latest value the server resolved, with the instant it belongs to.
    public struct ServerLatestReading: Equatable, Sendable {
        public let value: Double
        public let at: Date?
    }

    /// HealthLog#1976 — BMI's latest reading as the server resolves it:
    /// `targets[BMI].current` (the latest weight over the profile height
    /// squared, the reading the Home card shows), dated with the summary BMI
    /// card's `updatedAt` (the weight card's instant). `nil` without a targets
    /// row or its `current`.
    nonisolated static func serverBMILatest(
        targets: InsightsTargetsResponseDTO?,
        summary: DashboardSummary?
    ) -> ServerLatestReading? {
        let row = targets?.targets.first { $0.type == InsightsMetricStatusDescriptor.bmiTargetType }
        guard let current = row?.current, current.isFinite else { return nil }
        return ServerLatestReading(value: current, at: summary?.metrics.first { $0.kind == .bmi }?.updatedAt)
    }

    /// The `.bmi` "Last measurement" point: the server's value, dated with the
    /// server's instant, else with the newest weight-derived point's (the same
    /// weigh-in). No server value, or nothing to date it with ⇒ `nil`, and the
    /// weight-derived point stays (a server before the targets route).
    nonisolated static func bmiLatestPoint(server: ServerLatestReading?, derived: Measurement?) -> SeriesPoint? {
        guard let server, let at = server.at ?? derived?.recordedAt else { return nil }
        return SeriesPoint(id: "server-bmi", at: at, value: server.value, secondary: nil)
    }
}
