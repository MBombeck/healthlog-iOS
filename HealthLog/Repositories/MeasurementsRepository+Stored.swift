import Foundation

/// The rows the last read of a metric left on the device, with the moment
/// they were written, and nothing asked of the server (#204). A metric
/// page draws them while its own read is on the wire.
///
/// `nil` without a row. The rows belong to the signed-in account: every
/// sign-out and switch empties the cache (`SWRCoordinator.invalidateAll()`),
/// and a read that crosses one comes back `nil` (`SWRCoordinator.peek`).
extension MeasurementsRepository {
    /// The stored answer of ``series(kind:days:forceRevalidate:)``.
    func storedSeries(kind: MetricKind, days: Int) async -> Cached<MeasurementSeries>? {
        let days = Self.clampDays(days)
        guard let swr, MeasurementSeriesWindows.isCached(days) else { return nil }
        guard let stored = await swr.peek(.measurementSeries(kind: kind, days: days), as: MeasurementSeries.self) else { return nil }
        return Cached(value: stored.value.onDeviceDays(), updatedAt: stored.updatedAt)
    }

    /// The stored answer of ``recent(kind:limit:)``, by the same routing.
    /// `nil` for steps: their page is made from a series
    /// (``measurements(fromCumulative:kind:)``), there is no row of it.
    func storedRecent(kind: MetricKind, limit: Int) async -> Cached<[Measurement]>? {
        guard !kind.prefersSeriesForRecent, let swr, MeasurementRecentLimits.isCached(limit),
              let type = Self.pageType(of: kind) else { return nil }
        guard let stored = await swr.peek(.measurementsRecentKind(type: type, limit: limit), as: [Measurement].self) else {
            return nil
        }
        return Cached(value: stored.value.filter { $0.kind == kind }, updatedAt: stored.updatedAt)
    }

    /// When the older of the rows a page was answered from was written: the
    /// series over `seriesDays` and the page of `pageLimit` readings, each
    /// `nil` where the page has none. The page falls back to the page of all
    /// kinds, as ``recent(kind:limit:)`` does when the kind's own fails.
    func oldestRow(kind: MetricKind, seriesDays: Int?, pageLimit: Int?) async -> Date? {
        guard let swr else { return nil }
        var written: [Date] = []
        if let seriesDays, let row = await swr.writtenAt(.measurementSeries(kind: kind, days: Self.clampDays(seriesDays))) {
            written.append(row)
        }
        if let pageLimit, !kind.prefersSeriesForRecent {
            var row: Date?
            if let type = Self.pageType(of: kind) {
                row = await swr.writtenAt(.measurementsRecentKind(type: type, limit: pageLimit))
            }
            if row == nil { row = await swr.writtenAt(.measurementsRecent(limit: pageLimit)) }
            if let row { written.append(row) }
        }
        return written.min()
    }

    /// The cache type ``recent(kind:limit:)`` stores the page of `kind` under.
    private static func pageType(of kind: MetricKind) -> String? {
        guard let typeKey = kind.availabilitySummaryKey else { return nil }
        if kind.isCumulative { return "\(typeKey):day" }
        return kind == .bloodPressure ? MeasurementRecentLimits.bloodPressurePairType : typeKey
    }
}
