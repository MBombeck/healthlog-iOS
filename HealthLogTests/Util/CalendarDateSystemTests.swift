import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// A phone set to the region Thailand runs on the Buddhist calendar, one set to
/// the Japanese calendar counts the years of an era. The wire counts Gregorian
/// years. A day picked, sent and read back must stay itself on all of them.
@Suite("Wire days on a phone with another calendar")
struct CalendarDateSystemTests {
    static let systems: [Calendar.Identifier] = [.gregorian, .buddhist, .japanese, .iso8601, .republicOfChina]
    static let zones = ["Asia/Bangkok", "Europe/Berlin", "America/New_York", "Pacific/Auckland"]

    private func calendar(_ system: Calendar.Identifier, _ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: system)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    /// Noon of 24 December 2026 in `zone`.
    private func christmasEve(_ zone: String) throws -> Date {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = try #require(TimeZone(identifier: zone))
        return try #require(gregorian.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 12)))
    }

    @Test("a picked day goes out in the Gregorian year", arguments: systems, zones)
    func pickedDay(system: Calendar.Identifier, zone: String) throws {
        let calendar = try calendar(system, zone)
        let picked = try christmasEve(zone)
        #expect(CalendarDate.key(forPicked: picked, calendar: calendar) == "2026-12-24")
        #expect(TimelineRepository.dayKey(picked, calendar: calendar) == "2026-12-24")
        #expect(CalendarDay(of: picked, calendar: calendar).key == "2026-12-24")
        #expect(LifeYearMonth(date: picked, calendar: calendar)?.wire == "2026-12")
    }

    @Test("a wire day comes back as itself", arguments: systems, zones)
    func roundTrip(system: Calendar.Identifier, zone: String) throws {
        let calendar = try calendar(system, zone)
        for key in ["1983-05-04", "2024-02-29", "2026-12-24", "2036-12-31"] {
            let noon = try #require(CalendarDate.localDay(key, calendar: calendar))
            #expect(CalendarDate.key(forPicked: noon, calendar: calendar) == key)
            let midnight = try #require(CalendarDate.localMidnight(key, calendar: calendar))
            #expect(CalendarDate.key(forPicked: midnight, calendar: calendar) == key)
            #expect(calendar.isDate(noon, inSameDayAs: midnight))
            let day = try #require(CalendarDay(key))
            #expect(day.key == key)
            #expect(calendar.isDate(day.noon(calendar: calendar), inSameDayAs: midnight))
            let marker = try #require(TimelineRepository.date(fromDayKey: key, calendar: calendar))
            #expect(TimelineRepository.dayKey(marker, calendar: calendar) == key)
        }
        let month = try #require(LifeYearMonth(year: 1999, month: 7))
        #expect(try LifeYearMonth(date: #require(month.date(calendar: calendar)), calendar: calendar) == month)
    }

    @Test("a birthday of 1983 is 43 years ago, not 586", arguments: systems)
    func age(system: Calendar.Identifier) throws {
        let calendar = try calendar(system, "Asia/Bangkok")
        let birthday = try #require(CalendarDate.localDay("1983-05-04", calendar: calendar))
        let now = try christmasEve("Asia/Bangkok")
        #expect(calendar.wireDays.dateComponents([.year], from: birthday, to: now).year == 43)
    }

    /// "1900" asked of the phone's calendar was the year 3918 in Japan and 2464
    /// in Saudi Arabia: the birthday picker of the first setup ran from there
    /// to today, which stops the app.
    @Test("pickers from 1900 to today have a beginning before their end", arguments: [
        Calendar.Identifier.gregorian, .buddhist, .japanese, .islamicUmmAlQura, .persian, .hebrew, .republicOfChina
    ])
    func earliest(system: Calendar.Identifier) throws {
        let calendar = try calendar(system, "Asia/Bangkok")
        let now = try christmasEve("Asia/Bangkok")
        let range = CalendarDay.past(calendar: calendar, now: now)
        #expect(range.lowerBound.key == "1900-01-01")
        #expect(range.upperBound.key == "2026-12-24")
        #expect(range.lowerBound.anchor < range.upperBound.anchor)
        let day = TimelineDay.date(TimelineDay.number(year: 2026, month: 12, day: 24), calendar: calendar)
        #expect(CalendarDate.key(forPicked: day, calendar: calendar) == "2026-12-24")
    }

    @Test("a window of day keys opens on the days it names", arguments: systems)
    func window(system: Calendar.Identifier) throws {
        let calendar = try calendar(system, "Asia/Bangkok")
        let window = try #require(ReportWindow(from: "2026-10-01", to: "2026-11-05"))
        let interval = try #require(try window.interval(calendar: calendar, now: christmasEve("Asia/Bangkok")))
        #expect(CalendarDate.key(forPicked: interval.start, calendar: calendar) == "2026-10-01")
        #expect(CalendarDate.key(forPicked: interval.end, calendar: calendar) == "2026-11-06")
    }
}
