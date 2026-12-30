import Foundation
@testable import HealthLog
import Testing

/// A day's value stands on its day, whatever zone the phone is in.
@Suite("Day values keep their day away from home")
struct SeriesDeviceDaysTests {
    static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt
    static let zones = ["Atlantic/Canary", "Europe/London", "America/New_York", "Asia/Tokyo", "Pacific/Auckland", "Europe/Berlin"]

    static func calendar(_ zone: String) -> Calendar {
        ProfileDay.calendar(in: TimeZone(identifier: zone) ?? .gmt)
    }

    static func series(_ kind: MetricKind, _ points: [SeriesPoint]) -> MeasurementSeries {
        MeasurementSeries(kind: kind, points: points, stats: SeriesStats(mean: 0, min: 0, max: 0, stdDev: 0, count: points.count))
    }

    /// How the server stores a step total: midnight of the account's zone.
    static func total(_ day: String, _ value: Double = 5000) throws -> SeriesPoint {
        try SeriesPoint(id: "row-\(day)", at: #require(ProfileDay.startOfDay(forKey: day, timeZone: berlin)), value: value, secondary: nil)
    }

    @Test(
        "a step total stands on its own day in every zone, the clock changes included",
        arguments: zones, ["2026-12-24", "2026-12-31", "2026-03-29", "2026-10-25", "2026-03-08", "2026-11-01"]
    )
    func stepTotals(zone: String, day: String) throws {
        let device = Self.calendar(zone)
        let placed = try Self.series(.steps, [Self.total(day)]).onDeviceDays(accountZone: Self.berlin, device: device)
        let point = try #require(placed.points.first)
        #expect(point.dayKey == day)
        #expect(ProfileDay.key(for: point.at, timeZone: device.timeZone) == day)
        #expect(point.at == device.startOfDay(for: point.at), "today's total must not lie in the future")
    }

    @Test("the server's day rows name their day", arguments: zones)
    func dayRows(zone: String) throws {
        let device = Self.calendar(zone)
        let start = try #require(ProfileDay.startOfDay(forKey: "2026-12-24", timeZone: Self.berlin))
        let row = SeriesPoint(id: "day:2026-12-24", at: start, value: 62, secondary: nil)
        let placed = Self.series(.pulse, [row]).onDeviceDays(accountZone: Self.berlin, device: device)
        #expect(placed.points.first.map { ProfileDay.key(for: $0.at, timeZone: device.timeZone) } == "2026-12-24")
    }

    @Test("a reading keeps its instant, at midnight too", arguments: zones)
    func readings(zone: String) throws {
        let midnight = try #require(ProfileDay.startOfDay(forKey: "2026-12-24", timeZone: Self.berlin))
        let readings = [
            SeriesPoint(id: "a", at: midnight, value: 72, secondary: nil),
            SeriesPoint(id: "b", at: midnight.addingTimeInterval(23.5 * 3600), value: 73, secondary: nil)
        ]
        let placed = Self.series(.weight, readings).onDeviceDays(accountZone: Self.berlin, device: Self.calendar(zone))
        #expect(placed.points.map(\.at) == readings.map(\.at))
        #expect(placed.points.allSatisfy { $0.dayKey == nil })
        let entry = SeriesPoint(id: "walk", at: midnight.addingTimeInterval(8.25 * 3600), value: 900, secondary: nil)
        let steps = Self.series(.steps, [entry]).onDeviceDays(accountZone: Self.berlin, device: Self.calendar(zone))
        #expect(steps.points.first?.at == entry.at, "an entry with a time of its own")
    }

    @Test("curve and figures speak of the same days, also after another trip", arguments: zones)
    func figuresAgree(zone: String) throws {
        let days = (0 ..< 40).map { ProfileDay.key("2026-10-10", addingDays: $0) }
        let raw = try Self.series(.steps, days.enumerated().map { try Self.total($1, Double(1000 * ($0 + 1))) })
        let home = SeriesDayStats(points: raw.points, timeZone: Self.berlin)
        let device = Self.calendar(zone)
        let away = raw.onDeviceDays(accountZone: Self.berlin, device: device)
        #expect(SeriesDayStats(points: away.points, timeZone: Self.berlin) == home)
        #expect(Set(away.points.map { device.startOfDay(for: $0.at) }).count == 40)
        #expect(away.points.map { ProfileDay.key(for: $0.at, timeZone: device.timeZone) } == days)

        // Kept on the phone and read again somewhere else.
        let kept = try JSONDecoder().decode(MeasurementSeries.self, from: JSONEncoder().encode(away))
        let next = kept.onDeviceDays(accountZone: Self.berlin, device: Self.calendar("America/New_York"))
        let there = try #require(TimeZone(identifier: "America/New_York"))
        #expect(next.points.map { ProfileDay.key(for: $0.at, timeZone: there) } == days)
    }

    @Test("weeks are cut from the days the person sees", arguments: zones)
    func weeks(zone: String) throws {
        // Monday to Sunday.
        let days = (0 ..< 7).map { ProfileDay.key("2026-12-14", addingDays: $0) }
        var device = Self.calendar(zone)
        device.firstWeekday = 2
        let placed = try Self.series(.steps, days.map { try Self.total($0) }).onDeviceDays(accountZone: Self.berlin, device: device)
        #expect(SeriesDownsampler.aggregate(placed.points, by: .week, calendar: device).count == 1)
    }
}
