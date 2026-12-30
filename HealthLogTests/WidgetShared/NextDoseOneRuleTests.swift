import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **The widget, the overview, the control and the app name one next dose.**
///
/// A morning dose nobody confirmed stayed the snapshot's `nextDose` for ever:
/// the widget never came to the evening one, and the control "Next dose taken"
/// booked the morning's hours later, or one a tap had already settled.
@MainActor
@Suite("One rule for the next dose on every surface")
struct NextDoseOneRuleTests {
    /// The one the surfaces read, not that of the machine the tests run on.
    private let calendar = Calendar.person

    private func date(_ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: hour, minute: minute))!
    }

    /// `spansDay`: as the web's assistant saves it, one window from the first
    /// time to the last and no grace of its own.
    private func med(
        _ id: String, hours: [Int], grace: Int? = nil, spansDay: Bool = false, cadence: Cadence = .daily,
        nextDueAt: Date? = nil, isOverdue: Bool? = nil
    ) -> Medication {
        Medication(
            id: id, name: id.uppercased(), dose: "1",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: cadence, timesOfDay: hours.map { TimeOfDay(hour: $0, minute: 0) },
                reminderGraceMinutes: grace, windowStart: TimeOfDay(hour: hours[0], minute: 0),
                windowEnd: spansDay ? hours.last.map { TimeOfDay(hour: $0, minute: 0) } : nil
            )]),
            notificationsEnabled: true, active: true, nextDueAt: nextDueAt, nextDueOverdue: isOverdue
        )
    }

    private func snapshot(_ meds: [Medication], at now: Date) -> WidgetSnapshot {
        WidgetSnapshot.make(medications: meds, derivedIntakes: [], now: now, calendar: calendar)
    }

    private func tap(
        _ dose: WidgetSnapshot.NextDose, _ kind: WidgetDoseOutcomeStore.Kind = .recorded, at: Date
    ) -> WidgetDoseOutcomeStore.Outcome {
        .init(medicationId: dose.medicationId, scheduledAt: dose.scheduledAt, kind: kind, at: at)
    }

    // MARK: - Past its time, still to be taken

    @Test("one dose a day, nobody confirmed it: named as overdue with its button until it counts as missed", arguments: [
        (9, 1), (11, 30), (12, 0)
    ])
    func overdueDoseStays(hour: Int, minute: Int) throws {
        let old = snapshot([med("a", hours: [8])], at: date(7, 30))
        let morning = try #require(old.nextDose)
        let now = date(hour, minute)
        #expect(old.surfacedDose(at: now) == morning)
        #expect(morning.isOverdue(at: now))
        #expect(!morning.isOverdue(at: date(8, 30)), "due, not overdue")
        #expect(MarkNextDoseTakenIntent.decide(snapshot: old, outcome: nil, ledger: [], now: now) == .record(morning))
        // What the app writes itself then says the same.
        #expect(snapshot([med("a", hours: [8])], at: now).nextDose == morning)
    }

    @Test("pressed again minutes after a take: the control books no dose more than an hour ahead")
    func secondPress() {
        let old = snapshot([med("a", hours: [8, 10])], at: date(7, 30))
        let taken = ResolvedDose(medicationId: "a", slotAt: date(8, 0), takenAt: date(8, 5), outcome: .taken)
        func decide(_ hour: Int, _ minute: Int, _ ledger: [ResolvedDose]) -> MarkNextDoseTakenIntent.Decision {
            MarkNextDoseTakenIntent.decide(snapshot: old, outcome: nil, ledger: ledger, now: date(hour, minute))
        }
        #expect(decide(8, 7, [taken]) == .secondTap)
        guard case let .record(later) = decide(8, 25, [taken]) else {
            Issue.record("after a quarter of an hour the next dose is booked")
            return
        }
        #expect(later.scheduledAt == date(10, 0))
        // Before 1.49.0 a late take is filed at its slot; the tap was later.
        let late = ResolvedDose(
            medicationId: "a", slotAt: date(8, 0), takenAt: date(8, 0), recordedAt: date(8, 25), outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin
        )
        #expect(decide(8, 30, [late]) == .secondTap)
        guard case .record = decide(8, 41, [late]) else {
            Issue.record("a quarter of an hour after the tap the next dose is booked")
            return
        }
        let other = ResolvedDose(medicationId: "b", slotAt: date(8, 0), takenAt: date(8, 5), outcome: .taken)
        guard case .record = decide(8, 7, [other]) else {
            Issue.record("another medication says nothing")
            return
        }
    }

    @Test("four hours after its time a daily dose counts as missed: still open, and none to name")
    func missedDoseLeaves() {
        let old = snapshot([med("a", hours: [8])], at: date(7, 30))
        #expect(old.surfacedDose(at: date(12, 1)) == nil)
        #expect(MarkNextDoseTakenIntent.decide(snapshot: old, outcome: nil, ledger: [], now: date(12, 1)) == .stillOpen)
        #expect(old.doseMoment(at: date(12, 1), now: date(12, 1), ledger: [], tap: nil).glance == .stillOpen)
        #expect(snapshot([med("a", hours: [8])], at: date(12, 1)).nextDose == nil)
    }

    @Test("an overdue dose makes room for a due one of another medication and comes back after it")
    func dueComesBeforeOverdue() throws {
        let old = snapshot([med("a", hours: [8]), med("b", hours: [12])], at: date(7, 30))
        #expect(old.surfacedDose(at: date(9, 30))?.medicationId == "a")
        let noon = try #require(old.surfacedDose(at: date(11)))
        #expect(noon.medicationId == "b")
        #expect(old.surfacedDose(at: date(11), settled: { $0 == noon })?.medicationId == "a")
    }

    @Test("the server's own instant decides when a dose is missed")
    func serverInstantWins() {
        let row = MedicationIntake(
            id: "r", medicationId: "a", scheduledAt: date(8), status: .pending,
            doseState: ServerDoseState(state: "due", dueAt: date(7), slotInstant: date(8), missedAfter: date(14))
        )
        let old = WidgetSnapshot.make(medications: [med("a", hours: [8])], derivedIntakes: [row], now: date(8), calendar: calendar)
        #expect(old.surfacedDose(at: date(13, 59))?.medicationId == "a")
        #expect(old.surfacedDose(at: date(14, 1)) == nil)
    }

    /// 2026-11-25 is a Wednesday.
    @Test("a weekly injection stays for four days while the server calls it open, and is not made up without its word")
    func weeklyInjection() throws {
        let slot = date(8)
        let nextDay = slot.addingTimeInterval(26 * 3600)
        let open = med("a", hours: [8], cadence: .weekdays([.wed]), nextDueAt: slot, isOverdue: true)
        let written = snapshot([open], at: nextDay)
        let dose = try #require(written.nextDose)
        #expect(dose.scheduledAt == slot)
        #expect(dose.isOverdue(at: nextDay))
        #expect(MarkNextDoseTakenIntent.decide(snapshot: written, outcome: nil, ledger: [], now: nextDay) == .record(dose))
        #expect(snapshot([open], at: slot.addingTimeInterval(97 * 3600)).nextDose == nil)

        let taken = med("a", hours: [8], cadence: .weekdays([.wed]), nextDueAt: slot.addingTimeInterval(7 * 86400), isOverdue: false)
        #expect(snapshot([taken], at: nextDay).nextDose == nil, "taken elsewhere, never offered again")
        #expect(snapshot([med("a", hours: [8], cadence: .weekdays([.wed]))], at: nextDay).nextDose == nil)

        let morning = snapshot([med("a", hours: [8], cadence: .weekdays([.wed]))], at: date(7, 30))
        let evening = MarkNextDoseTakenIntent.decide(snapshot: morning, outcome: nil, ledger: [], now: date(21))
        #expect(try evening == .record(#require(morning.nextDose)))
    }

    @Test("two doses past their time: after the tap on one, the widget names the other")
    func bothOverdueAreKnown() throws {
        let written = snapshot([med("a", hours: [8]), med("b", hours: [8])], at: date(8, 10))
        let first = try #require(written.nextDose)
        let other = try #require(written.surfacedDose(at: date(8, 11), settled: { $0 == first }))
        #expect(other.medicationId != first.medicationId)
    }

    // MARK: - A window over the whole day

    @Test("a medication from the web with several times: widget, control and app name the same dose all day", arguments: [
        [8, 18], [8, 13, 20]
    ], [7 * 60, 12 * 60 + 30])
    func webWindow(hours: [Int], writtenAt: Int) {
        let medication = med("a", hours: hours, spansDay: true)
        let old = snapshot([medication], at: date(0, writtenAt))
        for minute in stride(from: writtenAt, through: 23 * 60 + 45, by: 15) {
            let now = date(0, minute)
            let named = old.surfacedDose(at: now)
            #expect(named == snapshot([medication], at: now).nextDose, "\(now)")
            let app = MedicationLiveActivityPlan.openOccurrence(medication: medication, intakes: [], now: now, calendar: calendar)
            if let app { #expect(named?.scheduledAt == app.at, "\(now)") }
            // Never one the server counts as missed because the next one's time has begun.
            if let named {
                let next = hours.map { date($0) }.first { $0 > named.scheduledAt }
                if let next { #expect(now <= next.addingTimeInterval(-3600), "\(now)") }
            }
            let decision = MarkNextDoseTakenIntent.decide(snapshot: old, outcome: nil, ledger: [], now: now)
            // A dose the snapshot is too old to vouch for is never booked, nor
            // is a later one past it: one of today has come since.
            let come = hours.map { date($0) }.filter { $0 <= now && $0 > old.generatedAt }
            let isOld = come.contains {
                WidgetTimelinePolicy.isNextDoseUntrusted(generatedAt: old.generatedAt, scheduledAt: $0, now: now)
            }
            let otherwise: MarkNextDoseTakenIntent.Decision = named.map { .record($0) } ?? (come.isEmpty ? .noDose : .stillOpen)
            #expect(decision == (isOld ? .stale : otherwise), "\(now)")
        }
        if hours.contains(13) {
            #expect(old.surfacedDose(at: date(13, 5))?.scheduledAt == date(13))
            #expect(old.surfacedDose(at: date(20, 5))?.scheduledAt == date(20))
        } else {
            #expect(old.surfacedDose(at: date(17))?.scheduledAt == date(18))
        }
    }

    // MARK: - The next dose

    @Test("a missed morning dose makes room for the next one, in the widget as in the app", arguments: [60, 90, 180])
    func missedDoseMakesRoom(grace: Int) throws {
        let meds = [med("a", hours: [8, 13], grace: grace)]
        let old = snapshot(meds, at: date(7, 30))
        let morning = try #require(old.nextDose)
        #expect(morning.openUntil == date(8).addingTimeInterval(Double(grace) * 60))
        for minutes in stride(from: 0, through: 6 * 60, by: 15) {
            let now = date(7, 30).addingTimeInterval(Double(minutes) * 60)
            // What a snapshot written at that moment names.
            let app = snapshot(meds, at: now).nextDose
            #expect(old.surfacedDose(at: now)?.scheduledAt == app?.scheduledAt, "\(now)")
        }
    }

    @Test("the widget gets a frame right after each deadline")
    func framesAtTheDeadline() {
        let old = snapshot([med("a", hours: [8, 13], grace: 60)], at: date(7, 30))
        let frames = old.upcomingFrameDates(after: date(7, 30))
        #expect(frames.contains(date(9).addingTimeInterval(1)))
        #expect(frames.contains(date(14).addingTimeInterval(1)))
        #expect(frames.contains(date(12).addingTimeInterval(1)), "and when a dose can no longer be taken")
    }

    @Test("a snapshot written before the deadline was named still reads, with three hours")
    func olderSnapshot() throws {
        let current = snapshot([med("a", hours: [8, 13], grace: 60)], at: date(7, 30))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        var next = try #require(object["nextDose"] as? [String: Any])
        next.removeValue(forKey: "openUntil")
        object["nextDose"] = next
        let read = try JSONDecoder().decode(WidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(read.nextDose?.surfaceDeadline == date(11))
    }

    @Test("the control books the dose the widget names, at every moment", arguments: [false, true])
    func controlFollowsTheWidget(settled: Bool) throws {
        let snapshot = snapshot([med("a", hours: [8], grace: 60), med("b", hours: [9], grace: 60)], at: date(7, 30))
        let first = try #require(snapshot.nextDose)
        let tap = settled ? tap(first, at: date(7, 31)) : nil
        for minute in stride(from: 5, through: 200, by: 5) {
            let now = date(7, 30).addingTimeInterval(Double(minute) * 60)
            let moment = snapshot.doseMoment(at: now, now: now, ledger: [], tap: tap)
            let isSettled = moment.outcome?.settlesDose ?? false
            let decision = MarkNextDoseTakenIntent.decide(snapshot: snapshot, outcome: tap, ledger: [], now: now)
            switch (moment.dose, isSettled) {
            case (nil, _): #expect(decision == .stillOpen, "\(now)")
            case (_, true): #expect(decision == .alreadyRecorded, "\(now)")
            case let (dose?, false): #expect(decision == .record(dose), "\(now)")
            }
            if settled { #expect(decision != .record(first), "never a second time") }
        }
    }

    @Test("a double press books one dose, also when the app has written a newer snapshot in between")
    func doublePress() throws {
        let meds = [med("a", hours: [8]), med("b", hours: [8])]
        let before = snapshot(meds, at: date(7, 30))
        let first = try #require(before.nextDose)
        let pressed = tap(first, at: date(7, 40))
        let taken = MedicationIntake(id: "i", medicationId: first.medicationId, scheduledAt: first.scheduledAt, status: .taken)
        let after = WidgetSnapshot.make(
            medications: meds,
            derivedIntakes: [taken],
            now: date(7, 40).addingTimeInterval(1),
            calendar: calendar
        )
        let other = try #require(after.nextDose)
        #expect(other.medicationId != first.medicationId)
        for snapshot in [before, after] {
            let again = MarkNextDoseTakenIntent.decide(
                snapshot: snapshot, outcome: pressed, ledger: [], now: date(7, 40).addingTimeInterval(3)
            )
            #expect(again == .alreadyRecorded)
            let later = MarkNextDoseTakenIntent.decide(snapshot: snapshot, outcome: pressed, ledger: [], now: date(7, 41))
            guard case let .record(dose) = later else {
                Issue.record("\(later)")
                continue
            }
            #expect(dose.medicationId == other.medicationId, "a minute later it is a press for the other dose")
        }
    }

    @Test("an old snapshot is old, also when it names no dose")
    func oldWithoutDose() {
        let empty = WidgetSnapshot(nextDose: nil, compliance: .init(scheduled: 0, taken: 0), generatedAt: date(1))
        #expect(MarkNextDoseTakenIntent.decide(snapshot: empty, outcome: nil, ledger: [], now: date(20)) == .stale)
        #expect(MarkNextDoseTakenIntent.decide(snapshot: empty, outcome: nil, ledger: [], now: date(2)) == .noDose)
    }

    /// `nextDose` is what was due when the snapshot was written. Whoever acts
    /// on it or shows it asks the rule.
    @Test("no intent and no widget reads the snapshot's nextDose by itself")
    func nobodyReadsNextDoseAlone() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var read = 0
        for folder in ["HealthLog/Intents", "HealthLogWidgets"] {
            let names = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
            for name in names where name.hasSuffix(".swift") {
                read += 1
                let source = try String(contentsOf: root.appending(path: "\(folder)/\(name)"), encoding: .utf8)
                #expect(!source.contains("snapshot.nextDose"), "\(folder)/\(name)")
            }
        }
        #expect(read > 20)
    }
}

// swiftlint:enable force_unwrapping
