import Foundation
@testable import HealthLog
import Testing

/// The callout and the live value of a day's total.
@Suite("A day's total is no reading at midnight")
@MainActor
struct SeriesDayCalloutTests {
    private let at = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_766_570_000))

    @Test("a step total shows its day without a time and without the mean sign")
    func stepTotal() {
        let total = SeriesPoint(id: "row", at: at, value: 9000, secondary: nil, dayKey: "2025-12-24")
        let title = HLSeriesPointCallout.title(for: total, kind: .steps)
        #expect(!title.contains(HLTimeFormat.time(at)))
        #expect(!title.contains("Ø"))
        let summed = SeriesPoint(id: "day:2025-12-24", at: at, value: 400, secondary: nil, dayKey: "2025-12-24")
        #expect(!HLSeriesPointCallout.title(for: summed, kind: .activeEnergy).contains("Ø"))
        #expect(HLSeriesPointCallout.title(for: summed, kind: .pulse).hasPrefix("Ø"))
        let week = SeriesPoint(id: "agg-w-1", at: at, value: 9000, secondary: nil)
        #expect(HLSeriesPointCallout.title(for: week, kind: .steps).hasPrefix("Ø"), "a week of steps is the mean of its days")
        let reading = SeriesPoint(id: "m", at: at, value: 72, secondary: nil)
        #expect(HLSeriesPointCallout.title(for: reading, kind: .weight).contains(HLTimeFormat.time(at)))
    }

    @Test(
        "the live step count replaces today's total west of the account",
        arguments: ["Atlantic/Canary", "America/New_York", "Asia/Tokyo"]
    )
    func liveValue(zone: String) throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let device = try ProfileDay.calendar(in: #require(TimeZone(identifier: zone)))
        let start = try #require(ProfileDay.startOfDay(forKey: "2026-12-24", timeZone: berlin))
        let series = MeasurementSeries(
            kind: .steps,
            points: [SeriesPoint(id: "row", at: start, value: 100, secondary: nil)],
            stats: SeriesStats(mean: 0, min: 0, max: 0, stdDev: 0, count: 1)
        ).onDeviceDays(accountZone: berlin, device: device)
        let today = try #require(CalendarDate.localMidnight("2026-12-24", calendar: device))
        let live = ChartDetailStore.replacingTodayValue(
            in: series.points, liveValue: 4321, dayStart: today, dayEnd: today.addingTimeInterval(86400)
        )
        #expect(live.map(\.value) == [4321])
        #expect(live.first?.dayKey == "2026-12-24")
    }

    @Test("every way out of the series cache places the days")
    func everyReadPlacesDays() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HealthLog")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let url as URL in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            guard source.contains(".measurementSeries(kind:"), source.contains("MeasurementSeries.self") else { continue }
            #expect(source.contains(".onDeviceDays()"), "\(url.lastPathComponent) reads a series and leaves its days in the account's zone")
        }
    }
}
