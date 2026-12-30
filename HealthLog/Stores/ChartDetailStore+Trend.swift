import Foundation
import Observation

/// `ChartDetailStore` trend + year-over-year decoration (HeroStrip trend chips).
/// Extracted from `ChartDetailStore.swift` (file_length discipline — pure move,
/// no behaviour change).
@MainActor
public extension ChartDetailStore {
    // MARK: - Trend + year-over-year decoration

    /// Ordered 7/30/90-day regression slopes for the HeroStrip trend chips.
    /// Each entry pairs a window label key with the server `TrendSlope`.
    /// Empty when no comprehensive summary landed for this metric.
    var trendSlopes: [(window: TrendWindow, slope: TrendSlope)] {
        Self.trendSlopes(from: metricSummary)
    }

    /// Pure helper — `nonisolated` so unit tests can pin the slope ordering
    /// without a live store load. Returns 7/30/90 windows in fixed order,
    /// skipping any the server omitted or sent without a direction.
    nonisolated static func trendSlopes(
        from summary: MetricSummary?
    ) -> [(window: TrendWindow, slope: TrendSlope)] {
        guard let summary else { return [] }
        // #151 (server v1.46) — a window with too few days answers `null`
        // (or a slope object with `direction: null`): no trend, so no chip.
        // Never read as "stable" and never as zero.
        let windows: [(TrendWindow, TrendSlope?)] = [
            (.week, summary.slope7), (.month, summary.slope30), (.quarter, summary.slope90)
        ]
        return windows.compactMap { window, slope in
            guard let slope, slope.direction != nil else { return nil }
            return (window, slope)
        }
    }

    /// Window descriptor for a trend chip — drives the short label ("7T" /
    /// "30T" / "90T") rendered next to each slope direction glyph.
    enum TrendWindow: Sendable {
        case week
        case month
        case quarter

        public var shortLabel: String {
            switch self {
            case .week: String(localized: "7d")
            case .month: String(localized: "30d")
            case .quarter: String(localized: "90d")
            }
        }
    }

    /// Server-computed 30-day average a year ago (`avg30LastYear`). The hero
    /// "vor 1 Jahr" row renders this baseline + a delta against the current
    /// 30-day average. `nil` when the server has no year-old window (user
    /// onboarded < 1y ago) or no summary landed.
    var avg30LastYear: Double? {
        metricSummary?.avg30LastYear
    }

    /// Delta of the current 30-day average against the year-ago baseline.
    /// `nil` when either side is missing. Positive = higher than a year ago.
    var deltaVsLastYear: Double? {
        Self.deltaVsLastYear(from: metricSummary)
    }

    /// Pure helper — `nonisolated` so the year-over-year delta math can be
    /// pinned in unit tests. Prefers the current 30-day average, falling
    /// back to `latest`, and returns `nil` when no baseline (`avg30LastYear`)
    /// or no current value exists.
    nonisolated static func deltaVsLastYear(from summary: MetricSummary?) -> Double? {
        guard let lastYear = summary?.avg30LastYear,
              let current = summary?.avg30 ?? summary?.latest else { return nil }
        return current - lastYear
    }

    /// The difference of two SUMMARY values in the user's unit: the factor
    /// alone, never the °F offset (+0.1 °C is +0.18 °F, not +32.2). Glucose
    /// converts too, unlike in ``convertDelta(_:units:)``: the summary is
    /// canonical, the series is not.
    func convertSummaryDelta(_ delta: Double, units: UnitPreferences) -> Double {
        effectiveUnits(units).displayDelta(delta, kind: kind)
    }

    /// The "1 year ago" line in the account's unit, `nil` without a year-old
    /// window. The view only prints it, so the conversion is decided here.
    internal func yearComparison(units: UnitPreferences) -> YearComparison? {
        guard let avg30LastYear else { return nil }
        return YearComparison(
            baseline: convertSummaryValue(avg30LastYear, units: units),
            delta: deltaVsLastYear.map { convertSummaryDelta($0, units: units) },
            unit: summaryDisplayUnit(units: units),
            fractionDigits: effectiveUnits(units).detailFractionDigits(for: kind)
        )
    }
}

/// The year-ago baseline and the change since, ready to print.
struct YearComparison: Equatable {
    let baseline: Double
    let delta: Double?
    let unit: String
    let fractionDigits: ClosedRange<Int>
}
