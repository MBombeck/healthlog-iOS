import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// The profile's zone can change while a form is open: it follows the phone,
/// or another device sets it. A day picked or read before stays that day.
@Suite("A picked day knows no zone")
struct CalendarDayTests {
    private static let losAngeles = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo") ?? .gmt

    private func instant(_ raw: String) throws -> Date {
        try #require(WireDate.instant(raw))
    }

    @Test("a birthday read in Los Angeles is the same day after the move to Tokyo, and goes out as it")
    func birthdayAcrossZones() throws {
        let stored = try instant("1990-05-14T12:00:00.000Z")
        let opened = PersonZone.$pinned.withValue(Self.losAngeles) { CalendarDay(birthday: stored) }
        // What forms held before: noon there, which Tokyo reads as the next day.
        let noonThere = PersonZone.$pinned.withValue(Self.losAngeles) { opened.noon() }
        #expect(PersonZone.$pinned.withValue(Self.tokyo) { CalendarDate.key(forPicked: noonThere) } == "1990-05-15")
        try PersonZone.$pinned.withValue(Self.tokyo) {
            #expect(opened == CalendarDay(birthday: stored), "nothing to save after the move")
            let data = try JSONEncoder().encode(ProfilePatch(dateOfBirth: .some(opened)))
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["dateOfBirth"] as? String == "1990-05-14")
        }
    }

    @Test("a course of treatment opened in Los Angeles sends nothing from Tokyo when untouched")
    func seriesAcrossZones() throws {
        let json = #"{"id":"s1","title":"Physio","kind":"THERAPY","startsOn":"2026-12-01","validUntil":"2027-03-01"}"#
        let series = try JSONDecoder.hlDefault.decode(TreatmentSeriesDTO.self, from: Data(json.utf8))
        let draft = PersonZone.$pinned.withValue(Self.losAngeles) { TreatmentSeriesDraft(editing: series) }
        PersonZone.$pinned.withValue(Self.tokyo) {
            #expect(draft.patch(against: series).isEmpty)
            #expect(draft.startsOn.key == "2026-12-01")
        }
    }

    @Test("the anchor a picker turns on gives the day back", arguments: ["1900-01-01", "1984-02-29", "2026-12-25"])
    func anchor(key: String) throws {
        let day = try #require(CalendarDay(key))
        #expect(CalendarDay(anchor: day.anchor) == day)
        // A wheel may add a time of day; the day is read in UTC all the same.
        #expect(CalendarDay(anchor: day.anchor.addingTimeInterval(86399)) == day)
    }

    @Test("today is asked in the person's zone, once")
    func today() throws {
        let now = try instant("2026-12-25T02:00:00Z")
        #expect(PersonZone.$pinned.withValue(Self.losAngeles) { CalendarDay(of: now).key } == "2026-12-24")
        #expect(PersonZone.$pinned.withValue(Self.tokyo) { CalendarDay(of: now).key } == "2026-12-25")
    }

    @Test("days and months later, over a leap day and a month's end")
    func adding() throws {
        #expect(try #require(CalendarDay("2024-02-28")).adding(.day, 1).key == "2024-02-29")
        #expect(try #require(CalendarDay("2026-11-30")).adding(.month, 3).key == "2027-02-28")
    }

    @Test("a day logged after the fact carries the clock time of now, today is now itself")
    func moment() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.tokyo
        let now = try instant("2026-12-25T02:15:30Z") // 11:15:30 in Tokyo
        #expect(CalendarDay(of: now, calendar: calendar).moment(at: now, calendar: calendar) == now)
        let earlier = try #require(CalendarDay("2026-12-20")).moment(at: now, calendar: calendar)
        #expect(try earlier == instant("2026-12-20T02:15:30Z"))
    }

    @Test("what is no day is none", arguments: ["", "heute", "2026-02-30", "2026-13-01"])
    func noDay(raw: String) {
        #expect(CalendarDay(raw) == nil)
        #expect(CalendarDay(year: 2027, month: 2, day: 29) == nil)
    }
}
