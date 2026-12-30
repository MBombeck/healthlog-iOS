import Foundation

/// **A date with no time of day**, as the server sends it: a filing date, a
/// dose date, a course day, an onset, a date of birth.
///
/// The server rule (`src/lib/tz/date-only.ts`): such a value is a
/// `YYYY-MM-DD` key, or an instant that stands for one. It is stored at noon
/// UTC, older rows and `@db.Date` columns at UTC midnight, and its calendar
/// date is the UTC date of that instant, the same in every zone.
///
/// Reading the instant in the device zone is the bug this type exists to
/// prevent: UTC midnight is the evening before everywhere west of UTC, and
/// noon UTC is already the next day from UTC+12 on (Auckland in summer is
/// UTC+13). Every reader goes through ``components(_:)`` or
/// ``components(ofStored:)`` and then works with the device calendar's own
/// day (``localDay(_:calendar:)``), so pickers, formatters and comparisons all
/// see the stated date.
///
/// The wire counts Gregorian years. A caller's calendar is used for its zone
/// only (``Swift.Calendar.wireDays``): a phone set to the region Thailand runs
/// on the Buddhist calendar, where today is a day of 2569, and one set to the
/// Japanese calendar counts the years of an era. Every other place that turns
/// a day into a key or a key into a day comes here or to ``ProfileDay``.
public enum CalendarDate {
    /// Year, month and day a wire value names: a bare `YYYY-MM-DD` key as
    /// written, an ISO instant by its UTC date. `nil` for anything else.
    public static func components(_ raw: String) -> DateComponents? {
        if raw.count == 10 {
            guard let anchor = ProfileDay.anchor(forKey: raw) else { return nil }
            return components(ofStored: anchor)
        }
        guard let instant = WireDate.instant(raw) else { return nil }
        return components(ofStored: instant)
    }

    /// Year, month and day of a stored date-only instant, read in UTC.
    public static func components(ofStored stored: Date) -> DateComponents {
        let parts = ProfileDay.utcCalendar.dateComponents([.year, .month, .day], from: stored)
        return DateComponents(year: parts.year, month: parts.month, day: parts.day)
    }

    /// Noon of the stated day in `calendar`'s zone: the value a device-zone
    /// formatter, a `DatePicker` or a `Calendar` comparison reads as that day.
    public static func localDay(_ raw: String, calendar: Calendar = .current) -> Date? {
        components(raw).flatMap { localDay($0, calendar: calendar) }
    }

    /// Noon, in `calendar`'s zone, of the day a stored date-only instant names.
    public static func localDay(ofStored stored: Date, calendar: Calendar = .current) -> Date {
        localDay(components(ofStored: stored), calendar: calendar) ?? stored
    }

    /// The `YYYY-MM-DD` of a day the person picked in `calendar` (a
    /// `DatePicker` running in the device zone). Sent as is, the server stores
    /// that day; an instant of local midnight was the day before in UTC
    /// everywhere east of it.
    public static func key(forPicked picked: Date, calendar: Calendar = .current) -> String {
        key(pickedParts(picked, calendar: calendar))
    }

    /// The `YYYY-MM-DD` of a year, month and day of the wire.
    public static func key(_ parts: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Year, month and day of a picked day, in the terms the wire uses.
    public static func pickedParts(_ picked: Date, calendar: Calendar = .current) -> DateComponents {
        calendar.wireDays.dateComponents([.year, .month, .day], from: picked)
    }

    /// Midnight of the stated day in `calendar`'s zone, for a day whose start
    /// matters (a window, a heatmap cell); ``localDay(_:calendar:)`` is noon.
    public static func localMidnight(_ raw: String, calendar: Calendar = .current) -> Date? {
        components(raw).flatMap { calendar.wireDays.date(from: $0) }
    }

    /// The first day the server takes for a birthday, a dose or an exam: noon of
    /// 1 January 1900. Asked of a phone's own calendar, "1900" is a year far
    /// ahead on most that are not Gregorian, and a range that ends today and
    /// starts there stops the app.
    public static func earliestAccepted(calendar: Calendar = .current) -> Date {
        localDay("1900-01-01", calendar: calendar) ?? .distantPast
    }

    /// True when an instant sits exactly on 00:00:00.000 or 12:00:00.000 UTC,
    /// the two anchors of a date-only value. A column that holds both kinds
    /// (a lab reading, a document's date that falls back to its upload time)
    /// tells them apart this way, like the server's `isNoonUtcAnchor`.
    public static func isAnchor(_ instant: Date) -> Bool {
        let milliseconds = Int64((instant.timeIntervalSince1970 * 1000).rounded())
        let ofDay = ((milliseconds % 86_400_000) + 86_400_000) % 86_400_000
        return ofDay == 0 || ofDay == 43_200_000
    }

    /// The calendar date of a stored date of birth, read the way the server
    /// reads it (`dateOfBirthKey`): an anchored value by its UTC date, the
    /// instant an older app build sent by its day in the account zone.
    public static func birthDay(
        ofStored stored: Date,
        accountTimeZone: TimeZone = ProfileDay.timeZone,
        calendar: Calendar = .current
    ) -> Date {
        let hourAnchored: Bool = {
            let parts = ProfileDay.utcCalendar.dateComponents([.hour, .minute, .second, .nanosecond], from: stored)
            return (parts.hour ?? 1) % 12 == 0 && parts.minute == 0 && parts.second == 0
                && (parts.nanosecond ?? 0) < 1_000_000
        }()
        if hourAnchored { return localDay(ofStored: stored, calendar: calendar) }
        let parts = ProfileDay.calendar(in: accountTimeZone).dateComponents([.year, .month, .day], from: stored)
        return localDay(DateComponents(year: parts.year, month: parts.month, day: parts.day), calendar: calendar) ?? stored
    }

    private static func localDay(_ parts: DateComponents, calendar: Calendar) -> Date? {
        var noon = parts
        noon.hour = 12
        return calendar.wireDays.date(from: noon)
    }
}

public extension Calendar {
    /// The Gregorian calendar in this calendar's zone: the one the server's
    /// years, months and days are counted in. Weekdays keep their first day.
    var wireDays: Calendar {
        guard identifier != .gregorian else { return self }
        var wire = Calendar(identifier: .gregorian)
        wire.timeZone = timeZone
        wire.locale = locale
        wire.firstWeekday = firstWeekday
        return wire
    }
}
