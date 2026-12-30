import Foundation

/// The page's last known state while its read is on the wire (#204).
///
/// A page used to stand empty for the length of a round trip on every start
/// of the app, with the curve of an hour ago on the device. It is drawn now,
/// dimmed like any reload and with its age over the values, and replaced as a
/// whole when the answer lands. When the answer does not come it stays, with
/// its age, beside the error. Whatever the page shows from an old row carries
/// that age, also when the cache answered the read itself (offline).
@MainActor
extension ChartDetailStore {
    /// How old a stored state may be to be drawn: a seventh of the range, one
    /// day at the most. Older, the page would open on a window that has moved.
    nonisolated static func storedStateLimit(rangeDays: Int) -> TimeInterval {
        min(1, Double(rangeDays) / 7) * 86400
    }

    /// Up to this age a row counts as current. A read answers from a series of
    /// 30 s and a page of 45 s without asking (`CacheKey.staleAfter`), so a
    /// younger row neither needs bridging nor an age.
    nonisolated static let currentFor: TimeInterval = 60

    /// Draws the stored series and page of the range when the page shows
    /// nothing yet. Both or neither: a series alone would head the page with
    /// a bucket average where the latest reading belongs.
    func showStoredStateIfEmpty(range: Range, limit: Int, now: Date = .now) async {
        guard series == nil, recentInRange.isEmpty else { return }
        let supportsSeries = Self.kindSupportsSeries(kind)
        var storedSeries: Cached<MeasurementSeries>?
        if supportsSeries {
            storedSeries = await measurementsRepo.storedSeries(kind: kind, days: range.rawValue)
            guard let storedSeries, !storedSeries.value.points.isEmpty else { return }
        }
        let storedPage: Cached<[Measurement]>? = if let storedSeries, kind.prefersSeriesForRecent {
            Cached(
                value: MeasurementsRepository.measurements(fromCumulative: storedSeries.value, kind: kind),
                updatedAt: storedSeries.updatedAt
            )
        } else {
            await measurementsRepo.storedRecent(kind: kind, limit: limit)
        }
        guard let storedPage else { return }

        let writtenAt = min(storedPage.updatedAt, storedSeries?.updatedAt ?? storedPage.updatedAt)
        let age = now.timeIntervalSince(writtenAt)
        let cutoff = now.addingTimeInterval(-Double(range.rawValue) * 86400)
        guard age > Self.currentFor, age <= Self.storedStateLimit(rangeDays: range.rawValue),
              storedPage.value.contains(where: { $0.recordedAt >= cutoff }) else { return }

        var drawn: MeasurementSeries?
        if let raw = storedSeries?.value {
            let rangeDays = range.rawValue
            drawn = await Task.detached(priority: .userInitiated) {
                Self.makeSeries(from: raw, rangeDays: rangeDays)
            }.value
        }
        // A newer load took over, or the page went away, while this one read.
        guard !Task.isCancelled else { return }
        series = drawn
        applyRecentPage(storedPage.value, currentRange: range, limit: limit)
        storedStateFrom = writtenAt
    }

    /// Reads off the rows how old the values of a finished read are. The server
    /// answered: its rows were written just now, no age. The cache answered in
    /// its place: the age of the older row, however old it is.
    ///
    /// `settles: false` only ever adds an age. The load calls it before it
    /// draws, so an old value is never on the page without one.
    func noteAge(
        of kind: MetricKind,
        seriesDays: Int?,
        pageLimit: Int?,
        startedAt: Date,
        settles: Bool = true
    ) async {
        let written = await measurementsRepo.oldestRow(kind: kind, seriesDays: seriesDays, pageLimit: pageLimit)
        guard !Task.isCancelled else { return }
        if let written, startedAt.timeIntervalSince(written) > Self.currentFor {
            storedStateFrom = written
        } else if settles {
            if storedStateFrom != nil || storedStateGaveWayAt != nil { storedStateGaveWayAt = .now }
            storedStateFrom = nil
        }
    }

    /// The failed page of a kind without a series, over a stored state: that
    /// state is all the page has, so it stays with its age and only the
    /// failure is told. Returns whether it did.
    func keepsStoredState(after failure: Error) -> Bool {
        guard storedStateFrom != nil, !Self.kindSupportsSeries(kind) else { return false }
        recordLoadFailure(failure)
        return true
    }

    // MARK: - The age in words

    /// The age of what the chart draws. A chosen part of the day has a read of
    /// its own: its points are old only once a newer read of them failed.
    private var chartStateFrom: Date? {
        guard activePartOfDay != nil else { return storedStateFrom }
        return partOfDayChart.phase == .failed ? partOfDayChart.readAt : nil
    }

    /// "Stand 14:32" for the chart alone (the full screen, VoiceOver).
    func chartAgeCaption(now: Date = .now) -> String? {
        Self.ageCaption(chartStateFrom, now: now)
    }

    /// "Stand 14:32" over the values of the page, the oldest of them.
    func pageAgeCaption(now: Date = .now) -> String? {
        Self.ageCaption([storedStateFrom, chartStateFrom].compactMap(\.self).min(), now: now)
    }

    /// The line over the values: their age and, once the answer is there, the
    /// moment it came. The line of a page that opened with an old state stays,
    /// so what stands under it does not jump up; a page that opened with
    /// current values has none.
    func pageAgeLine(now: Date = .now) -> String? {
        pageAgeCaption(now: now) ?? Self.ageCaption(storedStateGaveWayAt, now: now)
    }

    /// The time, with the day once that was not today.
    private static func ageCaption(_ from: Date?, now: Date) -> String? {
        guard let from else { return nil }
        let text = Calendar.current.isDate(from, inSameDayAs: now)
            ? HLTimeFormat.time(from)
            : HLDateFormat.dateTime(from, style: .abbreviated)
        return String(localized: "med.doseState.asOf \(text)")
    }
}
