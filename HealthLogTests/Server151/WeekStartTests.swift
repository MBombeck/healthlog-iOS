import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Server 1.51.0 (#216): `weekStart` / `weekStartDay` on `/api/auth/me`.
@Suite("Week start — server 1.51")
struct WeekStartTests {
    private func freshDefaults() -> UserDefaults {
        let name = "WeekStartTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func date(_ iso: String) -> Date {
        ISO8601DateFormatter().date(from: iso)!
    }

    private var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    // MARK: - A 1.50 server changes nothing

    @Test("Without the fields every calendar stays as it was")
    func olderServerChangesNothing() {
        let defaults = freshDefaults()
        HLWeekStart.record(weekStart: nil, weekStartDay: nil, defaults: defaults)
        #expect(HLWeekStart.stored(defaults: defaults) == nil)
        #expect(HLWeekStart.bucketFirstWeekday(defaults: defaults) == nil)
        let base = berlin
        #expect(HLWeekStart.bucketCalendar(base, defaults: defaults).firstWeekday == base.firstWeekday)
        #expect(HLWeekStart.displayFirstWeekday(stored: nil, device: 1) == nil)
        // The list's weekly sections fold exactly as before.
        let items = [date("2026-12-06T10:00:00Z")]
        let before = base.dateInterval(of: .weekOfYear, for: items[0])?.start
        let after = HLWeekStart.bucketCalendar(base, defaults: defaults).dateInterval(of: .weekOfYear, for: items[0])?.start
        #expect(before == after)
    }

    @Test("A server that stops sending the fields gives the old behaviour back")
    func absentFieldsClearTheMirror() {
        let defaults = freshDefaults()
        HLWeekStart.record(weekStart: "SUNDAY", weekStartDay: 7, defaults: defaults)
        #expect(HLWeekStart.stored(defaults: defaults) == .sunday)
        HLWeekStart.record(weekStart: nil, weekStartDay: nil, defaults: defaults)
        #expect(HLWeekStart.stored(defaults: defaults) == nil)
        #expect(HLWeekStart.bucketFirstWeekday(defaults: defaults) == nil)
    }

    // MARK: - Buckets fold on weekStartDay

    @Test("Week buckets fold on weekStartDay: Monday under AUTO, Sunday and Saturday when pinned")
    func bucketsFoldOnWeekStartDay() throws {
        let defaults = freshDefaults()
        let sunday = date("2026-12-06T10:00:00Z") // a Sunday
        HLWeekStart.record(weekStart: "AUTO", weekStartDay: 1, defaults: defaults)
        var calendar = HLWeekStart.bucketCalendar(berlin, defaults: defaults)
        #expect(try calendar.component(.weekday, from: #require(calendar.dateInterval(of: .weekOfYear, for: sunday)?.start)) == 2)

        HLWeekStart.record(weekStart: "SUNDAY", weekStartDay: 7, defaults: defaults)
        calendar = HLWeekStart.bucketCalendar(berlin, defaults: defaults)
        #expect(try calendar.component(.weekday, from: #require(calendar.dateInterval(of: .weekOfYear, for: sunday)?.start)) == 1)

        HLWeekStart.record(weekStart: "SATURDAY", weekStartDay: 6, defaults: defaults)
        calendar = HLWeekStart.bucketCalendar(berlin, defaults: defaults)
        #expect(try calendar.component(.weekday, from: #require(calendar.dateInterval(of: .weekOfYear, for: sunday)?.start)) == 7)
    }

    @Test("The downsampler's weekly means follow the calendar it is given")
    func downsamplerFolds() {
        var calendar = berlin
        calendar.firstWeekday = 1
        let points = [
            SeriesPoint(id: "sat", at: date("2026-12-05T10:00:00Z"), value: 10, secondary: nil), // Saturday
            SeriesPoint(id: "sun", at: date("2026-12-06T10:00:00Z"), value: 20, secondary: nil) // Sunday
        ]
        #expect(SeriesDownsampler.aggregate(points, by: .week, calendar: calendar).count == 2)
        calendar.firstWeekday = 2
        #expect(SeriesDownsampler.aggregate(points, by: .week, calendar: calendar).count == 1)
    }

    // MARK: - Calendars and weekday rows

    @Test("Calendars start on the pinned day, under AUTO on the device's first weekday")
    func displayStart() {
        #expect(HLWeekStart.displayFirstWeekday(stored: .monday, device: 1) == 2)
        #expect(HLWeekStart.displayFirstWeekday(stored: .sunday, device: 2) == 1)
        #expect(HLWeekStart.displayFirstWeekday(stored: .saturday, device: 2) == 7)
        #expect(HLWeekStart.displayFirstWeekday(stored: .auto, device: 1) == 1)
        #expect(HLWeekStart.displayFirstWeekday(stored: .auto, device: 2) == 2)
    }

    @Test("Weekday rows rotate and index from the first day")
    func rotation() {
        #expect(HLWeekStart.weekdayOrder(first: 2) == [2, 3, 4, 5, 6, 7, 1])
        #expect(HLWeekStart.weekdayOrder(first: 7) == [7, 1, 2, 3, 4, 5, 6])
        #expect(HLWeekStart.rowIndex(of: 2, first: 2) == 0)
        #expect(HLWeekStart.rowIndex(of: 1, first: 2) == 6)
        #expect(HLWeekStart.rowIndex(of: 1, first: 7) == 1)
        let symbols = ["S", "M", "T", "W", "T2", "F", "Sa"]
        #expect(HLWeekStart.rotated(symbols, first: 2) == ["M", "T", "W", "T2", "F", "Sa", "S"])
        #expect(HLWeekStart.rotated(symbols, first: 1) == symbols)
    }

    @Test("ISO weekdays map onto Calendar weekdays")
    func isoMapping() {
        #expect(HLWeekStart.calendarWeekday(isoWeekday: 1) == 2)
        #expect(HLWeekStart.calendarWeekday(isoWeekday: 6) == 7)
        #expect(HLWeekStart.calendarWeekday(isoWeekday: 7) == 1)
        #expect(HLWeekStart.calendarWeekday(isoWeekday: 0) == nil)
        #expect(HLWeekStart.monday.isoWeekday == 1)
        #expect(HLWeekStart.auto.isoWeekday == 1)
        #expect(HLWeekStart.sunday.isoWeekday == 7)
    }

    @Test("Date pickers keep the device calendar unless a day is pinned; weekday chips only reorder")
    @MainActor
    func pickersAndChips() {
        var base = berlin
        base.firstWeekday = 1
        #expect(WeekStartCalendarModifier.calendar(base, stored: nil).firstWeekday == 1)
        #expect(WeekStartCalendarModifier.calendar(base, stored: .auto).firstWeekday == 1)
        #expect(WeekStartCalendarModifier.calendar(base, stored: .monday).firstWeekday == 2)
        #expect(WeekStartCalendarModifier.calendar(base, stored: .saturday).firstWeekday == 7)
        #expect(CadenceWeekdayChips.order(firstWeekday: 2) == CadenceWeekdayChips.order)
        #expect(CadenceWeekdayChips.order(firstWeekday: 1) == [.sun, .mon, .tue, .wed, .thu, .fri, .sat])
        #expect(CycleCalendarGrid.weekdaySymbols(locale: Locale(identifier: "en_US"), firstWeekday: 1).first == "S")
    }

    @Test("The compliance grid keeps Monday on top unless told otherwise")
    func complianceGridRows() {
        // 2026-12-06 is a Sunday: Monday-first puts today in row 6,
        // Sunday-first in row 0.
        #expect(HLWeekStart.rowIndex(of: 1, first: 2) == 6)
        #expect(HLWeekStart.rowIndex(of: 1, first: 1) == 0)
    }

    // MARK: - Wire

    @Test("/me carries weekStart and weekStartDay; an older /me has neither")
    func decodesMe() throws {
        let new = try JSONDecoder().decode(
            AuthMeServerPrefs.self,
            from: Data(#"{"avatarUrl":null,"weekStart":"SUNDAY","weekStartDay":7}"#.utf8)
        )
        #expect(new.weekStart == "SUNDAY")
        #expect(new.weekStartDay == 7)
        let old = try JSONDecoder().decode(AuthMeServerPrefs.self, from: Data(#"{"avatarUrl":null}"#.utf8))
        #expect(old.weekStart == nil)
        #expect(old.weekStartDay == nil)
    }
}

// swiftlint:enable force_unwrapping
