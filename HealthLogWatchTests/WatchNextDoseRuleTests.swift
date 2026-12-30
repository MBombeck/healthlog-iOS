import Foundation
import Testing

/// **#364 (F2) — a morning dose nobody confirmed does not hide the next.**
@Suite("Watch next dose (#364)")
struct WatchNextDoseRuleTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func at(_ hour: Int, _ minute: Int = 0) -> Date {
        // 2026-12-23
        Date(timeIntervalSince1970: 1_797_984_000 + TimeInterval(hour * 3600 + minute * 60))
    }

    private func dose(
        _ id: String,
        _ hour: Int,
        taken: Bool = false,
        openUntil: Date? = nil,
        snoozedUntil: Date? = nil,
        reminded: Bool? = nil
    ) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: id, doseText: "", scheduledAt: Self.at(hour),
            isTaken: taken, isActionable: !taken, isInjection: false,
            openUntil: openUntil, snoozedUntil: snoozedUntil, isReminded: reminded
        )
    }

    private func snapshot(_ doses: [WatchSnapshot.Dose], nextDoseID: String? = nil) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: doses.count(where: \.isTaken), recentMoodScore: nil,
            signedIn: true, generatedAt: Self.at(7), nextDoseID: nextDoseID
        )
    }

    @Test("missed 08:00, open 20:00: the evening dose is next once the morning's time is over")
    func missedMorningDoesNotHideEvening() {
        let snap = snapshot([dose("d8", 8), dose("d20", 20)])
        #expect(snap.nextOpenDose(now: Self.at(7))?.id == "d8")
        #expect(snap.nextOpenDose(now: Self.at(11))?.id == "d8", "still inside its time")
        #expect(snap.nextOpenDose(now: Self.at(11, 1))?.id == "d20")
        #expect(snap.nextOpenDose(now: Self.at(19))?.id == "d20")
        #expect(snap.nextDoseBoundaries(after: Self.at(8)).contains(Self.at(11).addingTimeInterval(1)))
    }

    @Test("the schedule's own grace decides when the phone sent it")
    func scheduleGraceWins() {
        let snap = snapshot([dose("d8", 8, openUntil: Self.at(9)), dose("d20", 20)])
        #expect(snap.nextOpenDose(now: Self.at(9))?.id == "d8")
        #expect(snap.nextOpenDose(now: Self.at(9, 1))?.id == "d20")
    }

    @Test("the dose the phone names comes first, but not past its time")
    func phoneChoiceComesFirst() {
        let snap = snapshot([dose("a", 8), dose("b", 9)], nextDoseID: "b")
        #expect(snap.nextOpenDose(now: Self.at(8, 30))?.id == "b")
        #expect(snap.nextOpenDose(now: Self.at(12, 30)) == nil)
    }

    @Test("a dose without reminders gives way to one with, and still shows alone")
    func remindedDoseComesFirst() {
        let quiet = dose("quiet", 19, reminded: false)
        #expect(snapshot([quiet, dose("d20", 20, reminded: true)]).nextOpenDose(now: Self.at(18, 30))?.id == "d20")
        #expect(snapshot([quiet]).nextOpenDose(now: Self.at(18, 30))?.id == "quiet")
    }

    @Test("a snoozed dose stays nameable from its new time")
    func snoozedDoseKeepsItsGrace() {
        let snap = snapshot([dose("d8", 8, openUntil: Self.at(9), snoozedUntil: Self.at(10))])
        #expect(snap.nextOpenDose(now: Self.at(10, 30))?.id == "d8")
        #expect(snap.nextOpenDose(now: Self.at(11, 1)) == nil)
    }

    @Test("the face says still open, never all done, while a missed dose is left")
    func missedDoseIsNeverAllDone() {
        let missed = snapshot([dose("d8", 8), dose("d20", 20, taken: true)])
        #expect(missed.doseGlance(now: Self.at(21), calendar: Self.calendar) == .stillOpen)
        let done = snapshot([dose("d8", 8, taken: true)])
        #expect(done.doseGlance(now: Self.at(21), calendar: Self.calendar) == .allDone)
        #expect(done.doseGlance(now: Self.at(24), calendar: Self.calendar) == .unknown)
    }

    @Test("the new fields travel; a snapshot from an older phone reads without them")
    func wireIsAdditive() throws {
        let snap = snapshot(
            [dose("d8", 8, openUntil: Self.at(9), snoozedUntil: Self.at(10), reminded: true)], nextDoseID: "d8"
        )
        #expect(WatchTransport.decodeSnapshot(WatchTransport.encode(snapshot: snap)) == snap)

        let older = #"""
        {"signedIn":true,"generatedAt":"2026-12-23T07:00:00Z","doses":[{"id":"d8","medicationName":"M","doseText":"",
        "scheduledAt":"2026-12-23T08:00:00Z","isTaken":false,"isActionable":true,"isInjection":false}]}
        """#
        let decoded = try #require(WatchTransport.decodeSnapshot([WatchTransport.snapshotKey: Data(older.utf8)]))
        #expect(decoded.nextDoseID == nil)
        #expect(decoded.doses.first?.openUntil == nil)
        #expect(decoded.nextOpenDose(now: Self.at(8, 30))?.id == "d8")
    }
}
