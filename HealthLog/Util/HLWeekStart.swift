import Foundation

/// The first day of the week (server 1.51.0, #216).
///
/// `/api/auth/me` sends two fields from 1.51 on:
/// - `weekStart`, the account's choice: `AUTO`, `MONDAY`, `SATURDAY`, `SUNDAY`;
/// - `weekStartDay`, the ISO weekday (1 = Monday … 7 = Sunday) every week the
///   server builds starts on: the pinned day, Monday under `AUTO`.
///
/// The app uses them in two ways:
/// - **Week buckets it draws itself** (weekly chart means, the list's weekly
///   sections, "this week") fold on `weekStartDay`, so its weeks are the
///   server's (``bucketCalendar(_:defaults:)``).
/// - **Calendars and weekday rows** start on the pinned day; under `AUTO` on
///   the device's `Calendar.current.firstWeekday`, as the web follows the
///   region (``displayFirstWeekday(stored:device:)``).
///
/// A server without the fields (1.50 and older) leaves both mirrors empty,
/// and every caller keeps exactly what it did before. Medication interval
/// schedules never read any of this.
public enum HLWeekStart: String, CaseIterable, Sendable {
    case auto = "AUTO"
    case monday = "MONDAY"
    case saturday = "SATURDAY"
    case sunday = "SUNDAY"

    /// The Settings picker's words.
    public var label: String {
        switch self {
        case .auto: String(localized: "settings.week_start.auto")
        case .monday: String(localized: "settings.week_start.monday")
        case .saturday: String(localized: "settings.week_start.saturday")
        case .sunday: String(localized: "settings.week_start.sunday")
        }
    }

    /// Mirror of `weekStart`; absent when the server never sent it.
    public static let defaultsKey = "hl.settings.weekStart"
    /// Mirror of `weekStartDay` (ISO 1…7); absent when the server never sent it.
    public static let dayDefaultsKey = "hl.settings.weekStartDay"

    /// The pinned day as a `Calendar` weekday (1 = Sunday … 7 = Saturday);
    /// `nil` under `AUTO`.
    public var calendarWeekday: Int? {
        switch self {
        case .auto: nil
        case .monday: 2
        case .saturday: 7
        case .sunday: 1
        }
    }

    /// The ISO weekday the server folds on for this choice (`AUTO` is Monday).
    public var isoWeekday: Int {
        switch self {
        case .auto, .monday: 1
        case .saturday: 6
        case .sunday: 7
        }
    }

    /// An ISO weekday (1 = Monday … 7 = Sunday) as a `Calendar` weekday
    /// (1 = Sunday … 7 = Saturday), or `nil` outside 1…7.
    public static func calendarWeekday(isoWeekday: Int) -> Int? {
        guard (1 ... 7).contains(isoWeekday) else { return nil }
        return isoWeekday % 7 + 1
    }

    // MARK: - Mirrors

    /// The stored choice, or `nil` when the server never sent one.
    public static func stored(in raw: String?) -> HLWeekStart? {
        raw.flatMap(HLWeekStart.init(rawValue:))
    }

    public static func stored(defaults: UserDefaults = .standard) -> HLWeekStart? {
        stored(in: defaults.string(forKey: defaultsKey))
    }

    /// Takes the two `/me` fields. An absent or unknown field removes its
    /// mirror, so a server that stops sending them gives the old behaviour back.
    public static func record(weekStart: String?, weekStartDay: Int?, defaults: UserDefaults = .standard) {
        if let choice = stored(in: weekStart) {
            if defaults.string(forKey: defaultsKey) != choice.rawValue {
                defaults.set(choice.rawValue, forKey: defaultsKey)
            }
        } else if defaults.object(forKey: defaultsKey) != nil {
            defaults.removeObject(forKey: defaultsKey)
        }
        if let day = weekStartDay, calendarWeekday(isoWeekday: day) != nil {
            if defaults.object(forKey: dayDefaultsKey) as? Int != day {
                defaults.set(day, forKey: dayDefaultsKey)
            }
        } else if defaults.object(forKey: dayDefaultsKey) != nil {
            defaults.removeObject(forKey: dayDefaultsKey)
        }
    }

    /// A choice made in the app: the mirror and the day the server will fold on.
    public static func record(_ choice: HLWeekStart, defaults: UserDefaults = .standard) {
        record(weekStart: choice.rawValue, weekStartDay: choice.isoWeekday, defaults: defaults)
    }

    /// Logout: both mirrors belong to the account that leaves.
    public static func forget(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
        defaults.removeObject(forKey: dayDefaultsKey)
    }

    // MARK: - Week buckets

    /// The `Calendar` weekday week buckets start on, or `nil` without the
    /// server's `weekStartDay`.
    public static func bucketFirstWeekday(defaults: UserDefaults = .standard) -> Int? {
        guard let day = defaults.object(forKey: dayDefaultsKey) as? Int else { return nil }
        return calendarWeekday(isoWeekday: day)
    }

    /// `base` with its weeks folded on the server's `weekStartDay`; `base`
    /// unchanged when the server never sent one.
    public static func bucketCalendar(
        _ base: Calendar = .current,
        defaults: UserDefaults = .standard
    ) -> Calendar {
        guard let first = bucketFirstWeekday(defaults: defaults) else { return base }
        var calendar = base
        calendar.firstWeekday = first
        return calendar
    }

    // MARK: - Calendars and weekday rows

    /// The `Calendar` weekday a calendar or weekday row starts on: the pinned
    /// day, the device's under `AUTO`, `nil` when the server said nothing
    /// (the caller keeps its own start).
    public static func displayFirstWeekday(
        stored: HLWeekStart?,
        device: Int = Calendar.current.firstWeekday
    ) -> Int? {
        guard let stored else { return nil }
        return stored.calendarWeekday ?? device
    }

    /// The seven `Calendar` weekdays in row order, starting at `first`.
    public static func weekdayOrder(first: Int) -> [Int] {
        (0 ..< 7).map { (first - 1 + $0) % 7 + 1 }
    }

    /// The row of `weekday` in a week that starts on `first` (0…6).
    public static func rowIndex(of weekday: Int, first: Int) -> Int {
        ((weekday - first) % 7 + 7) % 7
    }

    /// Weekday symbols (`Calendar` order, Sunday first) rotated to start at
    /// `first`.
    public static func rotated(_ symbols: [String], first: Int) -> [String] {
        guard symbols.count == 7 else { return symbols }
        return weekdayOrder(first: first).map { symbols[$0 - 1] }
    }
}
