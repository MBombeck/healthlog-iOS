import Foundation
@testable import HealthLog
import Testing

/// The one time-of-day axis (#255): the pulse, SpO2 and HRV day curves,
/// the same-time comparison and the hypnogram.
@MainActor
@Suite("Chart hour axis")
struct HLChartHourAxisTests {
    private static func minutes(_ range: ClosedRange<Int>) -> [Int] {
        let span = IntradayPulseChartView.date(forMinute: range.lowerBound) ... IntradayPulseChartView.date(forMinute: range.upperBound)
        return HLChartDateAxis.clockTicks(in: span, timeZone: .gmt).map(IntradayPulseChartView.minute(of:))
    }

    @Test("a full day has a tick every six hours and none at its edges")
    func fullDay() {
        #expect(Self.minutes(0 ... 1440) == [360, 720, 1080])
    }

    @Test("a day still running keeps one to four ticks, away from the edges", arguments: 2 ... 23)
    func runningDay(hour: Int) {
        let ticks = Self.minutes(0 ... hour * 60)
        #expect(!ticks.isEmpty && ticks.count <= 4)
        for tick in ticks {
            #expect(Double(tick) >= Double(hour * 60) * HLChartDateAxis.edgeMargin)
            #expect(Double(tick) <= Double(hour * 60) * (1 - HLChartDateAxis.edgeMargin))
        }
    }

    @Test("a night reads in the zone it was slept in")
    func nightZone() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 23)))
        let end = start.addingTimeInterval(8 * 3600)
        let ticks = HLChartDateAxis.clockTicks(in: start ... end, timeZone: tokyo)
        #expect(ticks.map { calendar.component(.hour, from: $0) } == [0, 2, 4, 6])
    }

    @Test("the label is the app's own time of day")
    func label() {
        let noon = IntradayPulseChartView.date(forMinute: 720)
        #expect(HLChartDateAxis.clockLabel(noon, timeZone: .gmt) == HLTimeFormat.clock(minutesAfterMidnight: 720))
    }
}
