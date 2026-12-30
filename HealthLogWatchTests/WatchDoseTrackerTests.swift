import Foundation
import Testing

/// **#364 (F1) — "later" and "skip" are not "taken".** The watch listed
/// every tapped dose under "Taken" with a green check, whatever was chosen,
/// and a snoozed dose could not be confirmed until the app restarted.
@Suite("Watch dose choices (#364)")
struct WatchDoseTrackerTests {
    private static let eight = Date(timeIntervalSince1970: 1_790_000_000)
    private static let tap = eight.addingTimeInterval(300)

    private func dose(
        _ id: String = "d8",
        taken: Bool = false,
        actionable: Bool = true,
        snoozedUntil: Date? = nil,
        phase: String? = nil
    ) -> WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: "Med", doseText: "", scheduledAt: Self.eight,
            isTaken: taken, isActionable: actionable, isInjection: false,
            snoozedUntil: snoozedUntil, phase: phase
        )
    }

    private func snapshot(_ doses: [WatchSnapshot.Dose], at generatedAt: Date) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: 0, recentMoodScore: nil,
            signedIn: true, generatedAt: generatedAt
        )
    }

    private func tracker(_ status: WatchIntakeStatus, minutes: Int = 30) -> WatchDoseTracker {
        var tracker = WatchDoseTracker()
        tracker.record(doseID: "d8", actionID: "a1", status: status, at: Self.tap, snoozeMinutes: minutes)
        return tracker
    }

    // MARK: - One case per action

    @Test("a take is being sent until the phone answers, then taken; it is not offered again")
    func takenWaitsForTheAnswer() {
        var tracker = tracker(.taken)
        #expect(tracker.display(of: dose(), now: Self.tap) == .sending)
        #expect(tracker.state(of: "d8") == .pending)
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: Self.tap.addingTimeInterval(5)))
        #expect(tracker.display(of: dose(), now: Self.tap.addingTimeInterval(5)) == .taken)
    }

    @Test("P6: without an answer it turns unsure, never taken and never open again, and an answer still counts", arguments: [
        WatchIntakeStatus.taken, .skipped
    ])
    func unansweredTurnsUnsure(status: WatchIntakeStatus) {
        var tracker = tracker(status)
        let limit = Self.tap.addingTimeInterval(WatchDoseTracker.answerWait)
        #expect(tracker.moments(after: Self.tap) == [limit])
        #expect(tracker.display(of: dose(), now: limit.addingTimeInterval(-1)) == .sending)
        #expect(tracker.display(of: dose(), now: limit) == .unsure)
        #expect(!tracker.display(of: dose(), now: limit.addingTimeInterval(36000)).isOpen)
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: limit.addingTimeInterval(60)))
        #expect(tracker.display(of: dose(), now: limit.addingTimeInterval(60)) == (status == .taken ? .taken : .skipped))
    }

    @Test("P6: the next day still knows a tap nobody answered, however long it waits (#386)")
    func unansweredOutlivesTheDay() {
        var tracker = WatchDoseTracker()
        tracker.record(doseID: "d8", actionID: "a1", status: .taken, at: Self.tap, snoozeMinutes: 30, dose: dose())
        let later = Self.tap.addingTimeInterval(16 * 3600)
        tracker.reconcile(with: snapshot([dose("next")], at: later))
        #expect(tracker.unanswered(besides: [dose("next")]).map(\.id) == ["d8"])
        #expect(tracker.unanswered(besides: [dose()]).isEmpty, "listed already")
        tracker.reconcile(with: snapshot([dose("next")], at: Self.tap.addingTimeInterval(6 * 24 * 3600)))
        #expect(tracker.marks.count == 1)
        tracker.reconcile(with: snapshot([dose("next")], at: Self.tap.addingTimeInterval(60 * 24 * 3600)))
        #expect(tracker.unanswered(besides: []).map(\.id) == ["d8"])
        // One of an older build has no dose to show in a row. It ends.
        var nameless = WatchDoseTracker()
        nameless.record(doseID: "d8", actionID: "a1", status: .taken, at: Self.tap, snoozeMinutes: 30)
        nameless.reconcile(with: snapshot([dose("next")], at: later))
        #expect(nameless.marks.count == 1)
        nameless.reconcile(with: snapshot([dose("next")], at: Self.tap.addingTimeInterval(8 * 24 * 3600)))
        #expect(nameless.marks.isEmpty)
    }

    @Test("P12: a dose resolved on the phone while the choice was open is not sent; one with a new id is, under that id")
    func choiceOnAnOldPicture() {
        let tapped = WatchSnapshot.Dose(
            id: "ahead", medicationName: "Med", doseText: "", scheduledAt: Self.eight, isTaken: false, isActionable: true,
            isInjection: false, medicationID: "m1"
        )
        func now(taken: Bool) -> WatchSnapshot {
            snapshot([WatchSnapshot.Dose(
                id: "row", medicationName: "Med", doseText: "", scheduledAt: Self.eight, isTaken: taken, isActionable: !taken,
                isInjection: false, medicationID: "m1"
            )], at: Self.tap)
        }
        let tracker = WatchDoseTracker()
        #expect(tracker.doseToSend(for: tapped, in: now(taken: true), now: Self.tap) == nil)
        #expect(tracker.doseToSend(for: tapped, in: now(taken: false), now: Self.tap)?.id == "row")
        #expect(tracker.doseToSend(for: tapped, in: snapshot([], at: Self.tap), now: Self.tap)?.id == "ahead", "the phone answers")
        #expect(self.tracker(.taken).doseToSend(for: dose(), in: snapshot([dose()], at: Self.tap), now: Self.tap) == nil)
    }

    @Test("later stays open with its new time, and can still be taken")
    func laterStaysOpen() {
        var tracker = tracker(.snoozed, minutes: 45)
        let until = Self.tap.addingTimeInterval(45 * 60)
        #expect(tracker.display(of: dose(), now: Self.tap) == .open(snoozedUntil: until))
        #expect(tracker.display(of: dose(), now: until) == .open(snoozedUntil: nil), "the new time has come")

        tracker.record(doseID: "d8", actionID: "a2", status: .taken, at: Self.tap.addingTimeInterval(60), snoozeMinutes: 45)
        #expect(tracker.display(of: dose(), now: Self.tap.addingTimeInterval(60)) == .sending)
        // The late answer to the snooze does not touch the take.
        tracker.resolve(WatchAck(id: "a1", outcome: .failed, at: Self.tap.addingTimeInterval(61)))
        #expect(tracker.state(of: "d8") == .pending)
    }

    @Test("skipped leaves the open list and never reads as taken")
    func skippedIsNotTaken() {
        var tracker = tracker(.skipped)
        #expect(tracker.display(of: dose(), now: Self.tap) == .sending)
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: Self.tap))
        #expect(tracker.display(of: dose(), now: Self.tap) == .skipped)
    }

    @Test("a dose nobody touched follows the snapshot, a missed one included")
    func untouchedFollowsSnapshot() {
        let tracker = WatchDoseTracker()
        #expect(tracker.display(of: dose(), now: Self.tap).isOpen)
        #expect(tracker.display(of: dose(phase: "missed"), now: Self.tap.addingTimeInterval(36000)).isOpen)
        #expect(tracker.display(of: dose(taken: true, actionable: false), now: Self.tap) == .taken)
        #expect(tracker.display(of: dose(actionable: false), now: Self.tap) == .skipped)
        let until = Self.tap.addingTimeInterval(600)
        #expect(tracker.display(of: dose(snoozedUntil: until), now: Self.tap) == .open(snoozedUntil: until))
    }

    // MARK: - The phone's answer

    @Test("a failed write opens the dose again and says so", arguments: [WatchIntakeStatus.taken, .skipped, .snoozed])
    func failureReopens(status: WatchIntakeStatus) {
        var tracker = tracker(status)
        tracker.resolve(WatchAck(id: "a1", outcome: .failed, at: Self.tap.addingTimeInterval(5)))
        #expect(tracker.display(of: dose(), now: Self.tap.addingTimeInterval(5)) == .open(snoozedUntil: nil))
        #expect(tracker.state(of: "d8") == .failed)
    }

    @Test("a failure gives way once the phone shows the dose as taken")
    func failureOfATakenDoseClears() {
        var tracker = tracker(.taken)
        tracker.resolve(WatchAck(id: "a1", outcome: .failed, at: Self.tap.addingTimeInterval(5)))
        tracker.reconcile(with: snapshot([dose(taken: true, actionable: false)], at: Self.tap.addingTimeInterval(9)))
        #expect(tracker.state(of: "d8") == nil)
    }

    @Test("a choice waits for a snapshot that shows it", arguments: [WatchIntakeStatus.taken, .skipped, .snoozed])
    func choiceSurvivesAnUnrelatedSnapshot(status: WatchIntakeStatus) {
        var tracker = tracker(status)
        // A mood change pushed before the phone got to the tap.
        tracker.reconcile(with: snapshot([dose()], at: Self.tap.addingTimeInterval(20)))
        #expect(tracker.state(of: "d8") == .pending)
        // The answer came; the snapshot on the wrist is still the older one.
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: Self.tap.addingTimeInterval(30)))
        tracker.reconcile(with: snapshot([dose()], at: Self.tap.addingTimeInterval(20)))
        #expect(tracker.state(of: "d8") == .saved)
    }

    @Test("the snapshot that shows the choice clears it, whichever came first")
    func reflectedChoiceClears() {
        let later = Self.tap.addingTimeInterval(20)
        var taken = tracker(.taken)
        taken.reconcile(with: snapshot([dose(taken: true, actionable: false)], at: later))
        #expect(taken.marks.isEmpty)

        var skipped = tracker(.skipped)
        skipped.reconcile(with: snapshot([dose(actionable: false)], at: later))
        #expect(skipped.marks.isEmpty)

        var snoozed = tracker(.snoozed)
        snoozed.reconcile(with: snapshot([dose(snoozedUntil: Self.tap.addingTimeInterval(1800), phase: "snoozed")], at: later))
        #expect(snoozed.marks.isEmpty)
    }

    @Test("an earlier snooze of the same dose does not swallow the new one")
    func secondSnoozeKeepsItsTime() {
        var tracker = tracker(.snoozed)
        tracker.reconcile(with: snapshot([dose(snoozedUntil: Self.tap.addingTimeInterval(60), phase: "snoozed")], at: Self.tap))
        #expect(tracker.display(of: dose(), now: Self.tap) == .open(snoozedUntil: Self.tap.addingTimeInterval(1800)))
    }

    @Test("snoozed on the phone without a time yet: the wrist keeps its own")
    func snoozeWithoutTimeKeepsLocalTime() {
        var tracker = tracker(.snoozed)
        tracker.resolve(WatchAck(id: "a1", outcome: .queued, at: Self.tap.addingTimeInterval(5)))
        tracker.reconcile(with: snapshot([dose(phase: "snoozed")], at: Self.tap.addingTimeInterval(60)))
        #expect(tracker.display(of: dose(), now: Self.tap) == .open(snoozedUntil: Self.tap.addingTimeInterval(1800)))
    }

    @Test("a take undone on the phone after the answer is open again")
    func undoneOnThePhone() {
        var tracker = tracker(.taken)
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: Self.tap.addingTimeInterval(5)))
        tracker.reconcile(with: snapshot([dose()], at: Self.tap.addingTimeInterval(120)))
        #expect(tracker.display(of: dose(), now: Self.tap.addingTimeInterval(120)).isOpen)
    }

    @Test("a dose that left the list takes its choice with it")
    func goneDoseIsForgotten() {
        var tracker = tracker(.taken)
        tracker.reconcile(with: snapshot([], at: Self.tap.addingTimeInterval(-60)))
        #expect(tracker.state(of: "d8") == .pending, "an older snapshot proves nothing")
        tracker.reconcile(with: snapshot([dose("other")], at: Self.tap.addingTimeInterval(30)))
        #expect(tracker.state(of: "d8") == .pending, "nor does one that came before the phone got to the tap")
        tracker.resolve(WatchAck(id: "a1", outcome: .saved, at: Self.tap.addingTimeInterval(40)))
        tracker.reconcile(with: snapshot([dose("other")], at: Self.tap.addingTimeInterval(60)))
        #expect(tracker.marks.isEmpty)
    }
}
