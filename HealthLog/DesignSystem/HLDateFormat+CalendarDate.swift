import Foundation

public extension HLDateFormat {
    /// A date-only wire value (``CalendarDate``) in the user's date style,
    /// on the day it states in every zone. Falls back to the raw string.
    static func calendarDate(
        _ raw: String,
        style: Style = .abbreviated,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> String {
        guard let day = CalendarDate.localDay(raw, calendar: calendar) else { return raw }
        return current(defaults: defaults).formatDate(day, style: style, timeZone: calendar.timeZone)
    }

    /// A stored date-only instant (a decoded `@db.Date` column, a noon-UTC
    /// filing date) in the user's date style, on the day it states.
    static func calendarDate(
        ofStored stored: Date,
        style: Style = .abbreviated,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> String {
        let day = CalendarDate.localDay(ofStored: stored, calendar: calendar)
        return current(defaults: defaults).formatDate(day, style: style, timeZone: calendar.timeZone)
    }

    /// An instant in the user's date style, read in `calendar`'s zone. The
    /// counterpart for a value that is a moment, so a test can pin the zone.
    static func instantDate(
        _ instant: Date,
        style: Style = .abbreviated,
        calendar: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> String {
        current(defaults: defaults).formatDate(instant, style: style, timeZone: calendar.timeZone)
    }
}
