import Foundation

/// The `from`/`to`/`dayAnchor` triple for a calendar read. Default mirrors the
/// server window (−90 … +180 days). Computed off the profile-zone calendar
/// (`ProfileDay`, #115 1.5).
///
/// Lives in `Models/Cycle` (Foundation-only) rather than next to `CycleStore`
/// because `CycleRepository.purgeAll()` (server-parity v1.16) invalidates the
/// default-window SWR keys, and the Repositories folder also compiles into the
/// widgets extension, which excludes the Stores layer.
public struct CycleCalendarWindow: Sendable, Hashable {
    public let from: String
    public let to: String
    public let dayAnchor: String

    public init(from: String, to: String, dayAnchor: String) {
        self.from = from
        self.to = to
        self.dayAnchor = dayAnchor
    }

    public static var `default`: CycleCalendarWindow {
        around(today: todayKey())
    }

    /// The default window anchored on `today`.
    static func around(today: String) -> CycleCalendarWindow {
        CycleCalendarWindow(
            from: shifted(today, days: -90),
            to: shifted(today, days: 180),
            dayAnchor: today
        )
    }

    /// The widest span `GET /api/cycle/calendar` serves
    /// (`MAX_SPAN_DAYS` in `src/app/api/cycle/calendar/route.ts`).
    public static let maxSpanDays = 400

    /// **M14 (Bughunt 3) — a window that holds the month the grid shows.**
    ///
    /// The default window reaches 90 days back and 180 ahead, and paging the
    /// grid further used to show empty months that hold data. A month inside
    /// the default keeps the default; one outside stretches it on that side,
    /// never past the server's 400-day limit. Day keys are `YYYY-MM-DD`, so
    /// they compare as strings.
    public static func covering(monthStart: String, monthEnd: String, today: String = todayKey()) -> CycleCalendarWindow {
        let base = around(today: today)
        if monthStart >= base.from, monthEnd <= base.to { return base }
        if monthStart < base.from {
            let to = min(base.to, shifted(monthStart, days: maxSpanDays))
            return CycleCalendarWindow(from: monthStart, to: max(to, monthEnd), dayAnchor: today)
        }
        let from = max(base.from, shifted(monthEnd, days: -maxSpanDays))
        return CycleCalendarWindow(from: min(from, monthStart), to: monthEnd, dayAnchor: today)
    }

    /// The window for the calendar month containing `date`, in the account zone.
    public static func covering(month date: Date, timeZone: TimeZone = ProfileDay.timeZone) -> CycleCalendarWindow {
        let calendar = ProfileDay.calendar(in: timeZone)
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        let startKey = ProfileDay.key(for: start, timeZone: timeZone)
        let days = calendar.range(of: .day, in: .month, for: date)?.count ?? 31
        return covering(monthStart: startKey, monthEnd: shifted(startKey, days: days - 1))
    }

    /// `YYYY-MM-DD` for "today" in the ACCOUNT zone. The server
    /// keys the calendar's days in the profile zone; "today" from the device
    /// zone put the window's anchor (and the grid's today ring) on a day the
    /// account is not on, for anyone whose phone and account disagree.
    public static func todayKey(date: Date = .now, timeZone: TimeZone = ProfileDay.timeZone) -> String {
        ProfileDay.key(for: date, timeZone: timeZone)
    }

    private static func shifted(_ day: String, days: Int) -> String {
        ProfileDay.key(day, addingDays: days)
    }
}
