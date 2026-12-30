import Foundation
@testable import HealthLog
import Testing

/// Which periods of the records page a day falls into.
///
/// The page stored only the narrowest period and took every wider one for
/// granted. A week does not lie inside a month or a year, so on the first of
/// January the record of 29 December stood under "This month" and "This year".
@Suite("Records: each period is asked on its own")
struct RecordPeriodTests {
    private static func calendar(firstWeekday: Int) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        calendar.firstWeekday = firstWeekday
        calendar.minimumDaysInFirstWeek = firstWeekday == 2 ? 4 : 1
        return calendar
    }

    private static func day(_ year: Int, _ month: Int, _ day: Int, in calendar: Calendar) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    @Test("Across New Year the week goes on, month and year do not", arguments: [1, 2])
    func newYear(firstWeekday: Int) throws {
        let calendar = try Self.calendar(firstWeekday: firstWeekday)
        let record = try Self.day(2026, 12, 29, in: calendar)
        func periods(_ day: Int) throws -> Set<TimeBucket> {
            try TimeBucket.buckets(achievedAt: record, now: Self.day(2027, 1, day, in: calendar), calendar: calendar)
        }
        #expect(try periods(1) == [.week, .allTime])
        #expect(try periods(2) == [.week, .allTime])
        // Sunday the third starts a new week only where weeks start on Sunday.
        #expect(try periods(3) == (firstWeekday == 1 ? [.allTime] : [.week, .allTime]))
        #expect(try periods(4) == [.allTime])
    }

    @Test("A month that turns in the middle of a week keeps week and year")
    func monthTurn() throws {
        let calendar = try Self.calendar(firstWeekday: 2)
        let periods = try TimeBucket.buckets(
            achievedAt: Self.day(2026, 9, 29, in: calendar), now: Self.day(2026, 10, 1, in: calendar), calendar: calendar
        )
        #expect(periods == [.week, .year, .allTime])
        #expect(TimeBucket.narrowest(of: periods) == .week)
    }

    @Test("Today is in every period, four years ago only in all time")
    func ends() throws {
        let calendar = try Self.calendar(firstWeekday: 2)
        let today = try Self.day(2026, 9, 16, in: calendar)
        #expect(TimeBucket.buckets(achievedAt: today, now: today, calendar: calendar) == Set(TimeBucket.allCases))
        #expect(try TimeBucket.buckets(achievedAt: Self.day(2022, 9, 16, in: calendar), now: today, calendar: calendar) == [.allTime])
        #expect(TimeBucket.narrowest(of: []) == .allTime)
    }

    @Test("A record is filed by the week start it is given")
    func weekStartCounts() async throws {
        let sunday = try Self.day(2026, 9, 13, in: Self.calendar(firstWeekday: 2))
        let monday = sunday.addingTimeInterval(86400)
        let record = PersonalRecordDTO(
            id: "r", userId: "u", metricType: "ACTIVITY_STEPS", metricSlot: nil, direction: .max, value: 1, unit: "steps",
            achievedAt: sunday, sourceMeasurementId: nil, source: "APPLE_HEALTH", externalId: nil, createdAt: sunday
        )
        for (first, sameWeek) in [(1, true), (2, false)] {
            let filed = try await PersonalRecordsStore.enrich(
                record: record, previousValue: nil, provider: nil, now: monday, calendar: Self.calendar(firstWeekday: first)
            )
            #expect(filed.buckets.contains(.week) == sameWeek, "weeks start on \(first)")
        }
    }
}
