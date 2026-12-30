import Foundation

/// M8 — the statistics under a metric chart, as the web reads them: over one
/// value per day (the day's mean; a cumulative kind already arrives as one
/// total per day), taken from the full series before anything is thinned
/// out for drawing (`computeWindowStats` over the daily slice in
/// `use-health-chart-view.ts`). Mean and median come from the days, so a
/// yearly view is not dragged by the busiest day. Minimum and maximum come
/// from the readings of the same window: "Max" names a value that was
/// measured, so it can never sit under the newest reading (beta-day, build
/// 328: "Max 83,0 kg", the mean of a day whose last weighing was 83,4 kg).
public struct SeriesDayStats: Sendable, Equatable {
    public struct Component: Sendable, Equatable {
        public let min: Double
        public let max: Double
        public let mean: Double
        public let median: Double
        /// Days with a value.
        public let count: Int

        public var seriesStats: SeriesStats {
            SeriesStats(mean: mean, min: min, max: max, stdDev: 0, count: count)
        }
    }

    public let primary: Component?
    /// The BP diastolic, `nil` for every other kind.
    public let secondary: Component?

    /// - Parameter perPoint: every point is a unit of its own instead of
    ///   being folded into its calendar day. Sleep sets it: its series is one
    ///   point per night, and a night is the unit the statistics speak of, so
    ///   a nap and the night on the same day are not averaged into one.
    public init(points: [SeriesPoint], timeZone: TimeZone, perPoint: Bool = false) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var primaryByDay: [Date: [Double]] = [:]
        var secondaryByDay: [Date: [Double]] = [:]
        for point in points {
            // A day's value names its day; only a reading is sorted into one.
            let named = point.dayKey.flatMap { ProfileDay.startOfDay(forKey: $0, timeZone: timeZone) }
            let day = perPoint ? point.at : named ?? calendar.startOfDay(for: point.at)
            if point.value.isFinite { primaryByDay[day, default: []].append(point.value) }
            if let secondary = point.secondary, secondary.isFinite {
                secondaryByDay[day, default: []].append(secondary)
            }
        }
        primary = Self.component(byDay: primaryByDay)
        secondary = Self.component(byDay: secondaryByDay)
    }

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func component(byDay: [Date: [Double]]) -> Component? {
        let readings = byDay.values.flatMap(\.self)
        guard let lowest = readings.min(), let highest = readings.max() else { return nil }
        let sorted = byDay.values.map(Self.mean).sorted()
        let mid = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
        return Component(
            min: lowest,
            max: highest,
            mean: mean(sorted),
            median: median,
            count: sorted.count
        )
    }
}
