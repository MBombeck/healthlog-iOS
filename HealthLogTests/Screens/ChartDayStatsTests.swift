import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// M8 — the stats under a chart read like the web's strip: mean and median
/// one value per day from the full series, for systolic and diastolic alike,
/// whatever the drawing thinned out. Min and max are readings of the same
/// window (beta-day, build 328), never a day's mean.
@Suite("Chart day stats (M8)", .serialized, .mockURLSession)
@MainActor
struct ChartDayStatsTests {
    private func makeStore() throws -> ChartDetailStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.5.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try ChartDetailStore(
            kind: .bloodPressure,
            measurementsRepo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true)),
            insightsRepo: MetricInsightsRepository(api: api),
            resolveLocale: { "de" }
        )
    }

    /// Three readings a day over `days` days at 08:00, 13:00 and 20:00 UTC;
    /// day 10 has the outlier diastolic 110 (with 80 and 82) and systolic 180.
    private func series(days: Int) -> MeasurementSeries {
        let start = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 00:00 UTC
        var points: [SeriesPoint] = []
        for day in 0 ..< days {
            for (n, hour) in [8, 13, 20].enumerated() {
                let at = start.addingTimeInterval(Double(day) * 86400 + Double(hour) * 3600)
                let outlierDay = day == 10
                let sys: Double = outlierDay && n == 0 ? 180 : 120
                let dia: Double = outlierDay ? [110, 80, 82][n] : 78
                points.append(SeriesPoint(id: "\(day)-\(n)", at: at, value: sys, secondary: dia))
            }
        }
        // The server's stats: raw extremes over every reading.
        let stats = SeriesStats(mean: 120.1, min: 120, max: 180, stdDev: 3, count: points.count)
        return MeasurementSeries(kind: .bloodPressure, points: points, stats: stats, unit: "mmHg")
    }

    @Test("A long window: means and medians per day, the extremes are the outlier readings themselves")
    func longWindowUsesDays() throws {
        let store = try makeStore()
        // 600 days of three readings: the drawing folds to weeks.
        store.series = ChartDetailStore.makeSeries(from: series(days: 600), rangeDays: 3650, dayZone: .gmt)
        let sys = try #require(store.stats)
        let dia = try #require(store.diastolicStats)
        // The highest reading, not the outlier day's mean (140 and 90.7).
        #expect(sys.max == 180)
        #expect(dia.max == 110)
        #expect(sys.min == 120)
        #expect(dia.min == 78)
        #expect(sys.count == 600)
        #expect(store.median == 120)
        #expect(store.diastolicMedian == 78)
    }

    @Test("Max is the newest weighing when it is the highest, not the mean of its day (beta-day 38)")
    func maxIsAReading() throws {
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        // Two weighings on the last day, 82,6 and 83,4: the day's mean is 83,0.
        let points = [
            SeriesPoint(id: "a", at: start.addingTimeInterval(8 * 3600), value: 81.8, secondary: nil),
            SeriesPoint(id: "b", at: start.addingTimeInterval(32 * 3600), value: 82.6, secondary: nil),
            SeriesPoint(id: "c", at: start.addingTimeInterval(36 * 3600), value: 83.4, secondary: nil)
        ]
        let day = try #require(SeriesDayStats(points: points, timeZone: .gmt).primary)
        #expect(day.max == 83.4)
        #expect(day.min == 81.8)
        #expect(abs(day.mean - (81.8 + 83.0) / 2) < 0.001) // Per day, as before.
        #expect(day.count == 2)
    }

    @Test("Days are cut in the profile zone")
    func daysInProfileZone() throws {
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        // 23:30 UTC and 00:30 UTC next day: two UTC days, one day in New York.
        let points = [
            SeriesPoint(id: "a", at: start.addingTimeInterval(23.5 * 3600), value: 100, secondary: nil),
            SeriesPoint(id: "b", at: start.addingTimeInterval(24.5 * 3600), value: 200, secondary: nil)
        ]
        let newYork = try #require(TimeZone(identifier: "America/New_York"))
        #expect(SeriesDayStats(points: points, timeZone: newYork).primary?.count == 1)
        #expect(SeriesDayStats(points: points, timeZone: .gmt).primary?.count == 2)
    }
}
