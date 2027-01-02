import Foundation

/// **Every page size a recent-measurements page is cached under, in one place.**
///
/// The recent pages are cached per limit (`CacheKey.measurementsRecent`) and
/// per type and limit (`CacheKey.measurementsRecentKind`), and the cache finds a
/// row only by its exact key. The write invalidation named a hand-written list
/// of limits and type keys that had drifted from the reads: the paired blood
/// pressure page (`BLOOD_PRESSURE_PAIR`), the 60 of the Vorsorge page and the
/// load-more pages of the measurement list were cached but never dropped by a
/// write, so a deleted reading stood there until the TTL (bughunt #10).
///
/// This is the one list, the way ``MeasurementSeriesWindows`` is for the
/// series. The reads cache only limits on it (``isCached(_:)``), and both
/// invalidations take their keys from ``kindScopedKeys(for:)`` and
/// ``recentPageKeys``. A page of another size (the list's load-more pages
/// beyond 400) is read from the server each time.
///
/// The source-filtered pages (`:src:`) of the management list stay outside:
/// they are read only when the source chip changes and fall back to the
/// unfiltered page.
public enum MeasurementRecentLimits {
    /// 7 the Vorsorge trend strip, 50 the recent page, 60 the Vorsorge
    /// detail, 400 the default page (chart detail, the list's first page),
    /// 2000 the chart's "All" range and the list's series fallback.
    public static let cached: [Int] = [7, 50, 60, 400, 2000]

    /// The type of the paired blood-pressure page
    /// (`recentBloodPressurePairScoped`).
    static let bloodPressurePairType = "BLOOD_PRESSURE_PAIR"

    /// Whether a recent page of this size goes through the cache.
    public static func isCached(_ limit: Int) -> Bool {
        cached.contains(limit)
    }

    /// The cache types the kind-scoped page of `kind` is stored under: the
    /// plain and the `groupBy=day` shape, and the paired page for blood
    /// pressure.
    static func kindScopedTypes(for kind: MetricKind) -> [String] {
        var types: [String] = []
        if let typeKey = kind.availabilitySummaryKey {
            types += [typeKey, "\(typeKey):day"]
        }
        if kind == .bloodPressure {
            types.append(bloodPressurePairType)
        }
        return types
    }

    /// Every cached kind-scoped page of `kind`.
    public static func kindScopedKeys(for kind: MetricKind) -> [CacheKey] {
        kindScopedTypes(for: kind).flatMap { type in
            cached.map { CacheKey.measurementsRecentKind(type: type, limit: $0) }
        }
    }

    /// Every cached all-kinds recent page.
    public static var recentPageKeys: [CacheKey] {
        cached.map { CacheKey.measurementsRecent(limit: $0) }
    }
}
