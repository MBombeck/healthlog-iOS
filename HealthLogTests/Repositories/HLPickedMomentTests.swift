import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// **HealthLog #2279: picked in the profile's zone, and a stored moment never
/// jumps**, not in the hour that is missing and not in the one that comes twice.
@Suite("Picked date and time: the person's zone, no jumps")
struct HLPickedMomentTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    private static let newYork = TimeZone(identifier: "America/New_York") ?? .gmt

    private static func instant(_ iso: String) -> Date {
        let format = ISO8601DateFormatter()
        if iso.contains(".") { format.formatOptions = [.withInternetDateTime, .withFractionalSeconds] }
        return format.date(from: iso) ?? .distantPast
    }

    /// What the system's picker makes of a wall clock.
    private static func picked(_ wall: String, in zone: TimeZone = berlin) -> Date {
        let n = wall.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: n[0], month: n[1], day: n[2], hour: n[3], minute: n[4])) ?? .distantPast
    }

    /// The table of the contract, `zeitzone-beim-eintragen.md` part 2.
    @Test("a new entry: the wall clock in the profile's zone", arguments: [
        ("2026-12-24 22:00", "America/New_York", "2026-12-25T09:00:00Z", "2026-12-25T03:00:00Z"),
        ("2026-03-29 02:30", "Europe/Berlin", "2026-04-01T09:00:00Z", "2026-03-29T01:30:00Z"),
        ("2026-10-25 02:30", "Europe/Berlin", "2026-10-26T09:00:00Z", "2026-10-25T00:30:00Z"),
        // While the second pass runs, and right after it.
        ("2026-10-25 02:30", "Europe/Berlin", "2026-10-25T01:31:00Z", "2026-10-25T01:30:00Z"),
        ("2026-10-25 02:30", "Europe/Berlin", "2026-10-25T02:05:00Z", "2026-10-25T00:30:00Z"),
        // Lord Howe goes back by half an hour.
        ("2026-04-05 01:45", "Australia/Lord_Howe", "2026-04-06T09:00:00Z", "2026-04-04T14:45:00Z"),
        ("2026-04-05 01:45", "Australia/Lord_Howe", "2026-04-04T15:16:00Z", "2026-04-04T15:15:00Z")
    ])
    func newEntry(wall: String, zone: String, now: String, expected: String) throws {
        let zone = try #require(TimeZone(identifier: zone))
        #expect(HLPickedMoment.settled(Self.picked(wall, in: zone), stored: nil, in: zone, now: Self.instant(now)) == Self
            .instant(expected))
    }

    @Test("an edit: the stored moment to the millisecond, else the pass closer to it", arguments: [
        ("2026-12-01 09:00", "2026-12-01T08:00:37.123Z", "2026-12-01T08:00:37.123Z"),
        ("2026-10-25 02:30", "2026-10-25T01:30:00Z", "2026-10-25T01:30:00Z"),
        ("2026-10-25 02:30", "2026-10-25T00:30:41Z", "2026-10-25T00:30:41Z"),
        ("2026-10-25 02:40", "2026-10-25T01:30:00Z", "2026-10-25T01:40:00Z"),
        ("2026-10-25 02:40", "2026-10-25T00:30:00Z", "2026-10-25T00:40:00Z"),
        ("2026-07-01 08:00", "2026-12-01T07:00:00Z", "2026-07-01T06:00:00Z")
    ])
    func edit(wall: String, stored: String, expected: String) {
        let settled = HLPickedMoment.settled(Self.picked(wall), stored: Self.instant(stored), in: Self.berlin)
        #expect(settled == Self.instant(expected))
    }

    @Test("every time of a plan reads back as it was set, on every day of the year")
    func clockTimes() {
        for minute in 0 ..< 1440 {
            let parts = HLClockTime.parts(HLClockTime.date(hour: minute / 60, minute: minute % 60))
            #expect(parts.hour * 60 + parts.minute == minute)
        }
    }

    @Test(
        "a calendar day picked and shown is the same day, wherever the phone is",
        arguments: [berlin, newYork, TimeZone(identifier: "Pacific/Auckland") ?? .gmt]
    )
    func calendarDay(zone: TimeZone) {
        PersonZone.$pinned.withValue(zone) {
            let day = CalendarDate.localDay("2026-12-25")
            #expect(day.map { CalendarDate.key(forPicked: $0) } == "2026-12-25")
        }
    }
}
