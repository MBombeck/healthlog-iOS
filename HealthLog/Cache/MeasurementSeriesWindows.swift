import Foundation

/// **Every window a measurement series is cached under, in one place.**
///
/// A series is cached per kind and window (`CacheKey.measurementSeries`), and
/// the cache finds a row only by its exact key. So a write has to name every
/// window, and a window missing from that list keeps showing the old series
/// until its TTL: the lists at the two places that invalidate had drifted
/// apart, and neither named 3650, the "All" range of the charts.
///
/// This is the one list. The read caches only windows on it
/// (``isCached(_:)``), and both invalidations take their keys from
/// ``keys(for:)``, so a row that no write would reach cannot exist.
public enum MeasurementSeriesWindows {
    /// The ranges of the charts, in days: the raw values of
    /// `ChartDetailStore.Range.allCases` (that type lives in the app, not in
    /// this module; `MeasurementSeriesWindowsTests` holds the two together).
    public static let chartRanges: [Int] = [1, 7, 30, 180, 365, 3650]

    /// Windows read beside the chart ranges: the sparkline of the personal
    /// records reads at least 90 days.
    public static let otherWindows: [Int] = [90]

    public static let all: [Int] = (chartRanges + otherWindows).sorted()

    /// Whether a series of this window goes through the cache. Any other
    /// window is read from the server each time.
    public static func isCached(_ days: Int) -> Bool {
        all.contains(days)
    }

    /// Every cached series row of `kind`.
    public static func keys(for kind: MetricKind) -> [CacheKey] {
        all.map { .measurementSeries(kind: kind, days: $0) }
    }
}
