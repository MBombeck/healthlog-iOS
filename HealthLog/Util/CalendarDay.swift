import Foundation

/// **A day the person picks**: a date of birth, a dose, an exam, an onset, the
/// start of a course of treatment.
///
/// Such a value is a date on the calendar, not a moment. Forms used to hold
/// noon of it in the person's zone and cut the key out again on saving. The
/// zone can change while a form is open (the profile follows the phone, or
/// another device sets it): noon in Los Angeles is four in the morning of the
/// next day in Tokyo, and the form moved a birthday it was never asked to
/// touch. A day therefore carries its `YYYY-MM-DD` and nothing else, from the
/// server's answer through the picker (``HLDatePicker/init(day:min:max:label:)``)
/// to the body that is sent. A zone is asked exactly once, for "today".
public struct CalendarDay: Hashable, Comparable, Sendable {
    /// The day as the server writes it, `YYYY-MM-DD`.
    public let key: String

    /// The day a wire value names (``CalendarDate/components(_:)``), `nil` for
    /// anything that is no day.
    public init?(_ raw: String) {
        guard let parts = CalendarDate.components(raw) else { return nil }
        key = CalendarDate.key(parts)
    }

    /// `nil` where the calendar has no such day (29 February 2027).
    public init?(year: Int, month: Int, day: Int) {
        self.init(CalendarDate.key(DateComponents(year: year, month: month, day: day)))
    }

    /// The day `moment` falls on for the person: "today" without arguments.
    public init(of moment: Date = .now, calendar: Calendar = .person) {
        key = CalendarDate.key(forPicked: moment, calendar: calendar)
    }

    /// The day of a UTC-midnight anchor (``anchor``).
    public init(anchor: Date) {
        key = ProfileDay.key(ofAnchor: anchor)
    }

    /// A stored date of birth (``CalendarDate/birthKey(ofStored:accountTimeZone:)``).
    public init(birthday stored: Date, accountTimeZone: TimeZone = ProfileDay.timeZone) {
        key = CalendarDate.birthKey(ofStored: stored, accountTimeZone: accountTimeZone)
    }

    /// UTC midnight of the day, what a picker running in UTC shows as it.
    public var anchor: Date {
        ProfileDay.anchor(forKey: key) ?? .distantPast
    }

    /// The day `value` calendar units later, never by way of a zone.
    public func adding(_ unit: Calendar.Component, _ value: Int) -> CalendarDay {
        ProfileDay.utcCalendar.date(byAdding: unit, value: value, to: anchor).map(CalendarDay.init(anchor:)) ?? self
    }

    /// The clock time of `now` on this day; today that is `now` itself.
    public func moment(at now: Date = .now, calendar: Calendar = .person) -> Date {
        let wire = calendar.wireDays
        guard CalendarDay(of: now, calendar: calendar) != self,
              let start = CalendarDate.localMidnight(key, calendar: calendar) else { return now }
        let time = wire.dateComponents([.hour, .minute, .second], from: now)
        return wire.date(
            bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: time.second ?? 0, of: start
        ) ?? start
    }

    /// Noon of the day in `calendar`'s zone, for a formatter that wants a `Date`.
    public func noon(calendar: Calendar = .person) -> Date {
        CalendarDate.localDay(key, calendar: calendar) ?? anchor
    }

    /// The first day the server takes for a birthday, a dose or an exam.
    public static let earliest = CalendarDay(anchor: CalendarDate.components("1900-01-01")
        .flatMap(ProfileDay.utcCalendar.date(from:)) ?? .distantPast)

    /// From ``earliest`` to today: what is entered after the fact.
    public static func past(calendar: Calendar = .person, now: Date = .now) -> ClosedRange<CalendarDay> {
        earliest ... max(earliest, CalendarDay(of: now, calendar: calendar))
    }

    public static func < (lhs: CalendarDay, rhs: CalendarDay) -> Bool {
        lhs.key < rhs.key
    }
}
