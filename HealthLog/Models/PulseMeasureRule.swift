import Foundation

/// **Which heart-rate statistic the summary's pulse card carries**, the
/// server's rule (`pulseTileMeasure`, HealthLog#2113, #242).
///
/// From 1.51.0 `GET /api/dashboard/summary` fills the `pulse` card with the
/// resting heart rate once the account has resting rows, the same figure the
/// web tile shows, and names it in `pulseMeasure`: `RESTING_HEART_RATE` or
/// `PULSE`. Value, sparkline, trend, verdict and last-seen then all describe
/// that statistic, so the card is labelled by it and opens its page.
///
/// An older server sends no field, and a name this build does not know reads
/// the same way: the card is the raw pulse, as before. The digest rule of
/// ``DashboardPulseTileSource`` still swaps in the resting tile on such a
/// server, so nothing changes there.
enum PulseMeasureRule {
    /// The two statistics, as `MeasurementType` names on the wire.
    static let order: [MetricKind] = [.restingHeartRate, .pulse]

    /// The kind for a `pulseMeasure` value, `nil` for a name this build does
    /// not know.
    static func kind(forWire wire: String) -> MetricKind? {
        order.first { $0.availabilitySummaryKey == wire }
    }

    /// The statistic `card` carries: its `pulseMeasure`, else the raw pulse.
    /// Any card but the pulse card is what its kind says.
    static func shownKind(of card: DashboardMetric) -> MetricKind {
        guard card.kind == .pulse else { return card.kind }
        return card.pulseMeasure ?? .pulse
    }

    /// The pulse card as the tile of the statistic it carries: a card the
    /// server filled with the resting heart rate becomes a resting tile, with
    /// that tile's title, VoiceOver label, state and detail page. Every other
    /// card comes back unchanged.
    static func tile(for card: DashboardMetric) -> DashboardMetric {
        let kind = shownKind(of: card)
        guard kind != card.kind else { return card }
        return DashboardMetric(
            id: card.id,
            kind: kind,
            title: String(localized: kind.descriptor.title),
            latestValue: card.latestValue,
            secondaryValue: card.secondaryValue,
            unit: card.unit,
            trend: card.trend,
            sparkline: card.sparkline,
            updatedAt: card.updatedAt,
            trendSentiment: card.trendSentiment,
            direction: card.direction,
            unitKey: card.unitKey,
            trendWindow: card.deliversTrendWindow ? .delivered(card.trendWindowDays) : .absent,
            pulseMeasure: card.pulseMeasure
        )
    }
}
