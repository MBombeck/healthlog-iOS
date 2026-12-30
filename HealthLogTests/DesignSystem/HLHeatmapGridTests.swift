import Foundation
@testable import HealthLog
import Testing

/// #257: adherence and mood stand on one grid, so its measures and dates
/// are one set of rules.
@Suite("HLHeatmapGrid — measures, dates and presence (#257)")
struct HLHeatmapGridTests {
    private static let widths: [CGFloat] = [320, 440, 466, 540, 616, 637, 669, 712, 744, 834, 919, 1032, 1133, 1376]
    private static let weekCounts = [1, 4, 5, 8, 12, 26, 53]

    /// The room of the grid in a card on a page `window` wide.
    private static func room(_ window: CGFloat) -> CGFloat {
        min(HLLayout.readableWidth, window - 2 * HLLayout.pageMargin) - 2 * HLLayout.cardInset - 16
    }

    @Test("The grid never runs out of its card, and its dots never grow over ten points")
    func staysInTheCard() {
        for window in Self.widths {
            for weeks in Self.weekCounts {
                let width = Self.room(window)
                let column = HLHeatmapMetrics.column(width: width, weeks: weeks)
                let gap = HLHeatmapMetrics.gap(weeks: weeks)
                let side = HLHeatmapMetrics.side(width: width, weeks: weeks)
                #expect(CGFloat(weeks) * column + CGFloat(weeks - 1) * gap <= width + 0.01, "\(weeks) weeks at \(window)")
                #expect(side <= column)
                #expect(side <= HLHeatmapMetrics.maximumSide)
                #expect(side >= 3, "\(weeks) weeks at \(window)")
            }
        }
    }

    @Test("On the phone twelve weeks and half a year keep the ten point dot")
    func phoneDots() {
        for weeks in [4, 5, 8, 12, 26] {
            #expect(HLHeatmapMetrics.side(width: Self.room(440), weeks: weeks) == 10)
        }
    }

    @Test("Every row has its letter up to half a year, every other one in a year")
    func letters() {
        #expect((0 ..< 7).allSatisfy { HLHeatmapMetrics.showsLabel(row: $0, weeks: 26) })
        #expect((0 ..< 7).filter { HLHeatmapMetrics.showsLabel(row: $0, weeks: 53) } == [0, 2, 4, 6])
    }

    @Test("Today stands in the last column on its weekday's row, days ahead are empty")
    func daysBack() {
        // Thursday (5) with the week starting on Monday (2): row 3.
        #expect(HLHeatmapMetrics.daysBack(row: 3, column: 11, weeks: 12, today: 5, firstWeekday: 2) == 0)
        #expect(HLHeatmapMetrics.daysBack(row: 0, column: 11, weeks: 12, today: 5, firstWeekday: 2) == 3)
        #expect(HLHeatmapMetrics.daysBack(row: 4, column: 11, weeks: 12, today: 5, firstWeekday: 2) == nil)
        #expect(HLHeatmapMetrics.daysBack(row: 4, column: 10, weeks: 12, today: 5, firstWeekday: 2) == 6)
        // The same day with the week starting on Sunday: row 4.
        #expect(HLHeatmapMetrics.daysBack(row: 4, column: 11, weeks: 12, today: 5, firstWeekday: 1) == 0)
    }

    @Test("The date of a cell is a start of day in the calendar it is given")
    func dates() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        // 2026-06-18T20:00Z is Friday the 19th in Tokyo.
        let now = try #require(ISO8601DateFormatter().date(from: "2026-06-18T20:00:00Z"))
        let today = HLHeatmapMetrics.date(row: 4, column: 11, weeks: 12, now: now, calendar: calendar, firstWeekday: 2)
        #expect(today == calendar.startOfDay(for: now))
        let monday = try #require(
            HLHeatmapMetrics.date(row: 0, column: 11, weeks: 12, now: now, calendar: calendar, firstWeekday: 2)
        )
        #expect(calendar.dateComponents([.day], from: monday, to: calendar.startOfDay(for: now)).day == 4)
        #expect(HLHeatmapMetrics.date(row: 5, column: 11, weeks: 12, now: now, calendar: calendar, firstWeekday: 2) == nil)
    }

    @Test("Both sections ask the same rule, each with its own span")
    func presence() throws {
        let now = Date(timeIntervalSince1970: 1_715_990_400)
        let calendar = Calendar.current
        func back(_ days: Int) throws -> Date {
            try #require(calendar.date(byAdding: .day, value: -days, to: now))
        }
        #expect(!HLHeatmapMetrics.hasEnoughHistory(oldest: nil, minimumDays: 1, now: now))
        for minimum in [MoodHeatmapSection.minHistoryDays, ComplianceHeatmapSection.minHistoryDays] {
            #expect(try !HLHeatmapMetrics.hasEnoughHistory(oldest: back(minimum - 1), minimumDays: minimum, now: now))
            #expect(try HLHeatmapMetrics.hasEnoughHistory(oldest: back(minimum), minimumDays: minimum, now: now))
        }
        #expect(try MoodHeatmapSection.hasEnoughHistory(in: [back(14)], now: now))
        #expect(try !MoodHeatmapSection.hasEnoughHistory(in: [back(13)], now: now))
    }
}
