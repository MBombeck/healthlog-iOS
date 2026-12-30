import Foundation

/// A day's value belongs to a day, not to an instant.
///
/// The server stores a day's step total at midnight of the account's zone, and
/// its `day:` rows start there too. Read in the phone's zone that midnight is
/// the evening before for everyone west of the account: in Tenerife the whole
/// curve of a Berlin account stood one day too early, with its best day, its
/// weeks and its streaks.
///
/// So the day is read once, in the account's zone, and the point is placed on
/// the start of that same day on the phone. Axis, weeks, streaks, "today" and
/// the callout then all speak of one day. A reading keeps its instant.
extension MeasurementSeries {
    /// Applied to a series on its way out of the repository, after the cache:
    /// the cache keeps what the server said, whatever zone the phone is in later.
    func onDeviceDays(accountZone: TimeZone = ProfileDay.timeZone, device: Calendar = .current) -> MeasurementSeries {
        let account = ProfileDay.calendar(in: accountZone)
        let placed = points.map { point in
            guard let day = point.day(kind: kind, account: account),
                  let start = CalendarDate.localMidnight(day, calendar: device) else { return point }
            return SeriesPoint(id: point.id, at: start, value: point.value, secondary: point.secondary, dayKey: day)
        }
        return replacing(points: placed)
    }
}

private extension SeriesPoint {
    /// The day this point stands for, when it is one: named by the server, by
    /// its `day:` id, or a day's total that sits exactly on the account's
    /// midnight. A total at any other time is a single entry.
    func day(kind: MetricKind, account: Calendar) -> String? {
        if let dayKey { return dayKey }
        if id.hasPrefix("day:") {
            let named = String(id.dropFirst("day:".count).prefix(10))
            return ProfileDay.anchor(forKey: named) == nil ? ProfileDay.key(for: at, timeZone: account.timeZone) : named
        }
        guard kind.isCumulative, account.startOfDay(for: at) == at else { return nil }
        return ProfileDay.key(for: at, timeZone: account.timeZone)
    }
}
