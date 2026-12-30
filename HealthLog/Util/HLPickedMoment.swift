import Foundation

/// **From the wall clock of a picker to a moment** (HealthLog #2279, the same
/// table on web, iPhone and Android).
///
/// The picker's own answer is not enough: in the hour that comes twice when
/// the clocks go back it always means the first one, and it drops the seconds.
/// An entry from the second 02:30 moved by an hour when the wheel was touched.
public enum HLPickedMoment {
    /// The moment to store for `picked`.
    ///
    /// - Parameter stored: the entry's own moment while it is edited, `nil` for
    ///   a new entry. The stored wall clock gives back the stored moment to the
    ///   millisecond, however far the wheel went in between, and an hour that
    ///   comes twice means the pass closer to it. A new entry means the first
    ///   pass, or the second while that one is running.
    public static func settled(_ picked: Date, stored: Date?, in zone: TimeZone, now: Date = .now) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute]
        let wall = calendar.dateComponents(parts, from: picked)
        if let stored, calendar.dateComponents(parts, from: stored) == wall { return stored }
        guard let first = calendar.date(from: wall),
              let second = secondPass(of: first, in: zone) else { return picked }
        if let stored {
            return abs(second.timeIntervalSince(stored)) < abs(first.timeIntervalSince(stored)) ? second : first
        }
        guard let change = zone.nextDaylightSavingTimeTransition(after: first) else { return first }
        let repeats = second.timeIntervalSince(first)
        return now >= change && now < change.addingTimeInterval(repeats) ? second : first
    }

    /// The later moment with the wall clock of `first`, where the clocks go
    /// back over it.
    private static func secondPass(of first: Date, in zone: TimeZone) -> Date? {
        guard let change = zone.nextDaylightSavingTimeTransition(after: first) else { return nil }
        let back = TimeInterval(zone.secondsFromGMT(for: first) - zone.secondsFromGMT(for: change))
        guard back > 0, change.timeIntervalSince(first) <= back else { return nil }
        return first.addingTimeInterval(back)
    }
}

/// **A time of day that belongs to no date**, such as a dose time of a plan.
/// It is held on a fixed day in GMT, where no change of the clocks can make an
/// hour vanish or come twice.
public enum HLClockTime {
    public static let zone = TimeZone.gmt

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }()

    public static func date(hour: Int, minute: Int = 0) -> Date {
        Date(timeIntervalSinceReferenceDate: TimeInterval((hour * 60 + minute) * 60))
    }

    public static func parts(_ date: Date) -> (hour: Int, minute: Int) {
        (calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
}
