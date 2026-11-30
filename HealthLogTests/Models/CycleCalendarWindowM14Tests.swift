import Foundation
@testable import HealthLog
import Testing

/// **M14 (Bughunt 3) — older months of the cycle calendar are read, not blank.**
///
/// The app loaded 90 days back and 180 ahead and paged without reloading, so
/// any month further back looked as if nothing had been logged. The server
/// serves any window up to 400 days (`MAX_SPAN_DAYS`).
@Suite("M14 — the cycle calendar window follows the shown month")
struct CycleCalendarWindowM14Tests {
    static let today = "2026-11-25"

    @Test("a month inside the default window keeps the default")
    func insideKeepsDefault() {
        let window = CycleCalendarWindow.covering(monthStart: "2026-10-01", monthEnd: "2026-10-31", today: Self.today)
        #expect(window.from == "2026-08-27")
        #expect(window.to == "2027-05-24")
    }

    @Test("an older month stretches the window back to its first day")
    func olderMonth() {
        let window = CycleCalendarWindow.covering(monthStart: "2026-03-01", monthEnd: "2026-03-31", today: Self.today)
        #expect(window.from == "2026-03-01")
        #expect(window.to >= "2026-11-25")
        #expect(window.dayAnchor == Self.today)
    }

    @Test("a month far back stays within the server's 400 days")
    func farBack() throws {
        let window = CycleCalendarWindow.covering(monthStart: "2024-01-01", monthEnd: "2024-01-31", today: Self.today)
        #expect(window.from == "2024-01-01")
        #expect(window.to <= "2025-02-04")
        #expect(window.to >= "2024-01-31")
        let from = try #require(ProfileDay.anchor(forKey: window.from))
        let to = try #require(ProfileDay.anchor(forKey: window.to))
        #expect(to.timeIntervalSince(from) / 86400 <= Double(CycleCalendarWindow.maxSpanDays))
    }

    @Test("a month beyond the forecast stretches forward")
    func later() {
        let window = CycleCalendarWindow.covering(monthStart: "2027-08-01", monthEnd: "2027-08-31", today: Self.today)
        #expect(window.to == "2027-08-31")
        #expect(window.from <= "2027-08-01")
    }
}
