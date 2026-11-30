import Foundation
@testable import HealthLog
import Testing

/// M15 (bughunt 6): the environment overview's `YYYY-MM-DD` keys were read at
/// UTC midnight and shown in the device zone, a day early west of UTC.
@Suite("Environment: day keys stay their day (M15)")
@MainActor
struct EnvironmentDayKeyTests {
    @Test("a day key is the same calendar day in a zone west of UTC", arguments: [
        "America/Los_Angeles", "Pacific/Honolulu", "Europe/Berlin", "Asia/Tokyo"
    ])
    func dayKeyKeepsItsDay(zone: String) throws {
        let timeZone = try #require(TimeZone(identifier: zone))
        let date = try #require(EnvironmentScreen.dayKeyDate("2026-11-24", timeZone: timeZone))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        #expect(calendar.dateComponents([.year, .month, .day], from: date)
            == DateComponents(year: 2026, month: 11, day: 24))
    }

    @Test("a malformed key is not a date")
    func malformedKey() {
        #expect(EnvironmentScreen.dayKeyDate("2026-02-30") == nil)
        #expect(EnvironmentScreen.dayKeyDate("soon") == nil)
    }
}
