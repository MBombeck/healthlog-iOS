import Foundation
@testable import HealthLog
import Testing

/// **A medication added in the afternoon.** The dose history names its slots
/// from earlier that day (HealthLog #2279). An intake entered right after
/// adding it counted for one of them, not for the evening's dose.
@Suite("Doses entered on the day a medication was added")
struct DoseAfterAddingTests {
    private typealias Rule = IntakeSlotAttributionTests

    /// Added at 16:00 on day 20; the slots before that yield to the others.
    private static func sentAfterAdding(_ takenAt: Date, _ hours: [Int]) -> Rule.Sent {
        let added = Rule.at(16, 0)
        let earlier = hours.filter { Rule.at($0, 0) < added }.map {
            MedicationDoseHistoryEnvelope.EarlierSlot(at: Rule.at($0, 0), timeOfDay: "\($0):00")
        }
        let rows = hours.filter { Rule.at($0, 0) >= added }.map {
            MedicationDoseHistoryRow(
                kind: "slot", at: Rule.at($0, 0), timeOfDay: "\($0):00", statusRaw: "upcoming", stateRaw: "upcoming"
            )
        }
        let ledger = MedicationDoseHistoryEnvelope(from: Rule.at(0, 0), to: Rule.at(23, 59), rows: rows, earlierSlots: earlier)
        return Rule.sent(takenAt, daySlots: IntakeSlotAttribution.openDaySlots(ledger, addedAt: added))
    }

    @Test("entered for a time before the medication was added, its earlier doses count as any other")
    func backfillBeforeAdding() {
        let sent = Self.sentAfterAdding(Rule.at(12, 5), [12, 18])
        #expect(sent.take == Rule.at(12, 0) && sent.skip == Rule.at(12, 0) && !sent.extra)
    }

    @Test("entered for a time after that they stand behind a dose up to six hours ahead")
    func takenAfterAdding() {
        let sent = Self.sentAfterAdding(Rule.at(16, 5), [8, 18])
        #expect(sent.take == Rule.at(18, 0) && sent.skip == Rule.at(18, 0) && !sent.extra)
        let due = Self.sentAfterAdding(Rule.at(21, 30), [8, 18])
        #expect(due.take == Rule.at(18, 0) && due.skip == Rule.at(18, 0))
    }

    @Test("with no such dose they count after all, late and named, and the switch makes it an extra one", arguments: [[8], [8, 23]])
    func onlyEarlierOnes(hours: [Int]) {
        let sent = Self.sentAfterAdding(Rule.at(16, 5), hours)
        #expect(sent.take == Rule.at(8, 0) && sent.skip == Rule.at(8, 0) && !sent.extra)
        let slot = IntakeSlotAttribution.DaySlot(instant: Rule.at(8, 0), time: Rule.tod(8), yieldsFrom: Rule.at(16, 0))
        let off = IntakeSlotAttribution.resolve(takenAt: Rule.at(16, 5), daySlots: [slot], skipped: false, countNear: false)
        #expect(off.nearSlot?.instant == Rule.at(8, 0) && off.countedSlot == nil)
    }

    @Test("added shortly after midnight: last evening's dose counts while it is at most six hours back")
    func addedAfterMidnight() {
        let evening = Rule.at(23, 30, day: 19)
        let ledger = MedicationDoseHistoryEnvelope(
            from: Rule.at(18, 0, day: 19), to: Rule.at(23, 59),
            rows: [MedicationDoseHistoryRow(
                kind: "slot", at: Rule.at(23, 30), timeOfDay: "23:30", statusRaw: "upcoming", stateRaw: "upcoming"
            )],
            earlierSlots: [.init(at: evening, timeOfDay: "23:30")]
        )
        let slots = IntakeSlotAttribution.openDaySlots(ledger, addedAt: Rule.at(0, 5))
        let sent = Rule.sent(Rule.at(0, 10), daySlots: slots)
        #expect(sent.take == evening && sent.skip == evening && !sent.extra)
        #expect(Rule.sent(Rule.at(5, 31), daySlots: slots).extra, "more than six hours back")
    }
}
