import Foundation
@testable import HealthLog
import Testing

/// An app that wrote regularly to Apple Health and then stopped is named,
/// by the Android app's rule (#298, `RunLogTest.kt`).
@Suite("Apple Health source log")
struct HealthKitSourceLogTests {
    private let now = Date(timeIntervalSince1970: 1_796_817_600) // 2026-12-09 12:00 UTC
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * 86400)
    }

    private func log(_ entries: [String: [Double]]) -> HealthKitSourceLog {
        var log = HealthKitSourceLog()
        for (app, days) in entries {
            log.note(bundleID: app, name: app, dates: days.map(daysAgo), now: now, calendar: calendar)
        }
        return log
    }

    @Test("wrote daily and stopped: named; an occasional app and one that still writes are not")
    func namesTheOneThatStopped() {
        let log = log(["daily": [9, 8, 7, 6, 5, 4, 3], "rare": [9, 3], "fresh": [5, 4, 3, 2, 1, 0.1]])
        #expect(log.quiet(now: now, calendar: calendar).map(\.name) == ["daily"])
        #expect(log.current(now: now).first?.name == "fresh")
        #expect(log.current(now: now).count == 3)
    }

    @Test("quiet for a day is not quiet yet, 48 hours are")
    func threshold() {
        #expect(log(["a": [7, 6, 5, 4, 3, 2, 1]]).quiet(now: now, calendar: calendar).isEmpty)
        #expect(log(["a": [7, 6, 5, 4, 3, 2]]).quiet(now: now, calendar: calendar).count == 1)
    }

    @Test("four of the seven days up to the newest reading are regular, three are not")
    func regularity() {
        #expect(log(["a": [9, 7, 5, 3]]).quiet(now: now, calendar: calendar).count == 1)
        #expect(log(["a": [10, 7, 5, 3]]).quiet(now: now, calendar: calendar).isEmpty)
    }

    @Test("the newest reading only moves forward and never past now; old days fall off")
    func merge() {
        var log = log(["a": [1]])
        log.note(bundleID: "a", name: "a", dates: [daysAgo(5), daysAgo(40)], now: now, calendar: calendar)
        #expect(log.sources["a"]?.newest == daysAgo(1))
        #expect(log.sources["a"]?.days.count == 2)
        log.note(bundleID: "a", name: "Renamed", dates: [daysAgo(-3)], now: now, calendar: calendar)
        #expect(log.sources["a"]?.newest == now)
        #expect(log.sources["a"]?.name == "Renamed")
        log.note(bundleID: "a", name: "a", dates: [], now: now, calendar: calendar)
        #expect(log.sources["a"]?.name == "Renamed")
    }

    @Test("longest quiet first, and an app put away two months ago is gone")
    func orderAndForgetting() {
        let log = log(["b": [6, 5, 4, 3], "a": [9, 8, 7, 6], "old": [64, 63, 62, 61]])
        #expect(log.quiet(now: now, calendar: calendar).map(\.name) == ["a", "b"])
    }

    @Test("one record per account, forgotten on logout")
    func perAccount() throws {
        let defaults = try #require(UserDefaults(suiteName: "HealthKitSourceLogTests.\(UUID().uuidString)"))
        HealthKitSourceLogStore.update(ownerID: "usr_a", defaults: defaults) { log in
            log.note(bundleID: "x", name: "Scale", dates: [now], now: now, calendar: calendar)
        }
        #expect(HealthKitSourceLogStore.load(ownerID: "usr_a", defaults: defaults).sources["x"]?.name == "Scale")
        #expect(HealthKitSourceLogStore.load(ownerID: "usr_b", defaults: defaults) == HealthKitSourceLog())
        HealthKitSourceLogStore.clear(for: "usr_a", defaults: defaults)
        #expect(HealthKitSourceLogStore.load(ownerID: "usr_a", defaults: defaults) == HealthKitSourceLog())
    }
}
