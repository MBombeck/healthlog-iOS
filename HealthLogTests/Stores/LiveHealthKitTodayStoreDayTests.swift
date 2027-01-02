import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Bughunt #19: the app outlives the night in memory, the morning has no
/// step yet and the HealthKit reader answers `nil`. The store kept
/// yesterday's total, so the step tile showed it as today's.
@Suite("Live HealthKit today store — day change")
@MainActor
struct LiveHealthKitTodayStoreDayTests {
    private final class Box: @unchecked Sendable {
        var now: Date
        var answer: Double?
        init(now: Date, answer: Double?) {
            self.now = now
            self.answer = answer
        }
    }

    private static var berlin: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    /// 25 Dec 2026, 23:30 in Berlin.
    private static let lateEvening = Date(timeIntervalSince1970: 1_798_237_800)

    private func makeStore(_ box: Box) -> LiveHealthKitTodayStore {
        LiveHealthKitTodayStore(
            cacheTTL: 30,
            calendar: Self.berlin,
            clock: { box.now },
            reader: { box.answer }
        )
    }

    @Test("after midnight a nil answer drops yesterday's total")
    func newDayDropsYesterday() async {
        let box = Box(now: Self.lateEvening, answer: 12400)
        let store = makeStore(box)
        await store.refresh()
        #expect(store.todayStepCount == 12400)
        box.now = Self.lateEvening.addingTimeInterval(8 * 3600) // 07:30 next day
        box.answer = nil
        await store.refresh()
        #expect(store.todayStepCount == nil)
    }

    @Test("the same day a nil answer keeps the last value (transient HealthKit error)")
    func sameDayKeepsValue() async {
        let box = Box(now: Self.lateEvening, answer: 12400)
        let store = makeStore(box)
        await store.refresh()
        box.now = Self.lateEvening.addingTimeInterval(10 * 60) // 23:40
        box.answer = nil
        await store.refresh()
        #expect(store.todayStepCount == 12400)
    }

    @Test("a day change within the cache window still reads again")
    func dayChangeBypassesTTL() async {
        let box = Box(now: Self.lateEvening.addingTimeInterval(29 * 60 + 50), answer: 12400) // 23:59:50
        let store = makeStore(box)
        await store.refresh()
        box.now = box.now.addingTimeInterval(20) // 00:00:10, inside the 30 s window
        box.answer = nil
        await store.refreshIfStale()
        #expect(store.todayStepCount == nil)
    }
}
