import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **Bughunt 5, M10 — the next-dose complication cuts at midnight.**
///
/// The dose line dropped a snapshot only after 16 hours, so last night's
/// "all taken" read "All done" until the early afternoon of the next day.
@Suite("Bughunt 5 — watch complication day rule (M10)")
struct WatchComplicationDayRuleTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func snapshot(generatedAt: Date) -> WatchSnapshot {
        WatchSnapshot(
            doses: [],
            scheduledCount: 2,
            takenCount: 2,
            recentMoodScore: nil,
            signedIn: true,
            generatedAt: generatedAt
        )
    }

    @Test("yesterday 21:30 with nothing open is stale for the dose line at 07:00 today")
    func yesterdayEveningIsStaleThisMorning() {
        let snap = snapshot(generatedAt: date(24, 21, 30))
        #expect(snap.doseGlance(now: date(25, 7), calendar: calendar) == .unknown)
    }

    @Test("the same evening it still stands, and the 16 hour cut-off still applies")
    func sameDayStandsAndAgeStillCuts() {
        let snap = snapshot(generatedAt: date(25, 0, 30))
        #expect(snap.doseGlance(now: date(25, 16), calendar: calendar) == .allDone)
        #expect(snap.doseGlance(now: date(25, 16, 31), calendar: calendar) == .unknown)
    }

    @Test("midnight is one of the timeline edges")
    func midnightEdge() {
        let snap = snapshot(generatedAt: date(24, 21, 30))
        #expect(snap.todayBoundaries(after: date(24, 22), calendar: calendar).first == date(25, 0))
    }
}
