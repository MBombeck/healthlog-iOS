import Foundation
import Testing

/// **#368, #320 — the dose widget with its settings, the card at dose
/// time, and what may be taken from the watch face.**
@Suite("Watch dose widget: settings, card and button (#368, #320)")
struct WatchDoseWidgetTests {
    private typealias Case = WatchDoseCase

    private static let extras = WatchSnapshotExtras(medications: [
        .init(id: "Lisinopril", name: "Lisinopril"), .init(id: "Zink", name: "Zink")
    ])

    private static func frame(_ snapshot: WatchSnapshot, _ hour: Double, _ tracker: WatchDoseTracker = .init()) -> WatchDoseFrame {
        snapshot.doseFrame(at: Case.at(hour), calendar: Case.calendar, tracker: tracker)
    }

    // MARK: One medication

    @Test("set to one medication, only its doses count")
    func oneMedication() {
        let snapshot = Case.snapshot([
            Case.dose("Zink", 8, .taken), Case.dose("Lisinopril", 8, .taken), Case.dose("Zink", 13), Case.dose("Lisinopril", 20)
        ], at: 12, extras: Self.extras)
        let all = Self.frame(snapshot, 12.5)
        #expect(all.dose?.medicationName == "Zink" && all.counts == .init(taken: 2, scheduled: 4))
        let one = Self.frame(snapshot.showing(medicationID: "Lisinopril").snapshot, 12.5)
        #expect(one.dose?.scheduledAt == Case.at(20) && one.counts == .init(taken: 1, scheduled: 2))
        #expect(snapshot.showing(medicationID: nil).snapshot == snapshot)
    }

    @Test("one medication that is done never speaks for the others")
    func oneIsDone() {
        let words = WatchWidgetWords(calendar: Case.calendar)
        let snapshot = Case.snapshot([Case.dose("Zink", 8, .taken), Case.dose("Lisinopril", 8)], at: 12, extras: Self.extras)
        let content = WatchWidgetContent.dose(
            Self.frame(snapshot.showing(medicationID: "Zink").snapshot, 12.5), setting: .init(medication: "Zink"), words: words
        )
        #expect(content.headline == .message(words.taken) && content.detail == "Zink")
        // Skipped is settled, not taken.
        let skipped = Case.snapshot([Case.dose("Zink", 8, .skipped)], at: 12, extras: Self.extras)
        let line = WatchWidgetContent.dose(
            Self.frame(skipped.showing(medicationID: "Zink").snapshot, 12.5), setting: .init(medication: "Zink"), words: words
        )
        #expect(line.headline == .message(words.nothingDue) && line.symbol != "checkmark.circle")
    }

    @Test("a medication that is gone is said to be gone, one the phone never listed is not")
    func goneMedication() {
        let known = Case.snapshot([Case.dose("Lisinopril", 20)], at: 12, extras: Self.extras)
        #expect(known.medication("Zink") == .known("Zink"))
        #expect(known.medication("x") == .gone)
        let older = Case.snapshot([Case.dose("Lisinopril", 20)], at: 12)
        #expect(older.medication("Lisinopril") == .known("Lisinopril") && older.medication("x") == .unknown)
        let words = WatchWidgetWords()
        for replacement in [WatchDoseSetting.Replacement.medicationGone, .moduleOff] {
            let setting = WatchDoseSetting(replacement: replacement)
            let line = WatchWidgetContent.dose(Self.frame(known, 12), setting: setting, words: words)
            #expect(line.name == nil && line.detail == nil, "no other medication in its place")
            #expect(WatchWidgetContent.doseRing(Self.frame(known, 12), setting: setting, words: words).fraction == 0)
        }
    }

    // MARK: Several at one time

    @Test("doses of one time stand together, one already tapped is not among them")
    func bundle() {
        let doses = [Case.dose("Lisinopril", 8), Case.dose("Zink", 8), Case.dose("Vitamin D", 8), Case.dose("Lisinopril", 9)]
        let snapshot = Case.snapshot(doses, at: 7.5)
        #expect(Self.frame(snapshot, 8).group.map(\.medicationName) == ["Lisinopril", "Zink", "Vitamin D"])
        #expect(!Self.frame(snapshot, 8).isTakeable, "the face has no room to say which ones")
        let tapped = Self.frame(snapshot, 8.1, Case.tapped(doses[1], at: 8))
        #expect(tapped.group.map(\.medicationName) == ["Lisinopril", "Vitamin D"])
    }

    @Test("\"mark all\" is offered for two or more that are due, per time")
    func markAll() {
        let open = [Case.dose("Zink", 7), Case.dose("Lisinopril", 8), Case.dose("Zink", 8), Case.dose("A", 20), Case.dose("B", 20)]
        func names(_ hour: Double) -> [[String]] {
            WatchDoseBundle.bundles(of: open, now: Case.at(hour)).map { $0.doses.map(\.medicationName) }
        }
        #expect(names(6.9).isEmpty)
        #expect(names(7) == [["Lisinopril", "Zink"]])
        #expect(names(19) == [["Lisinopril", "Zink"], ["A", "B"]])
    }

    // MARK: The button

    @Test("the button is there for the one dose that is due and known to be open", arguments: [
        (6.9, false), (7.0, true), (8.0, true), (10.9, true), (11.1, false)
    ])
    func button(hour: Double, isThere: Bool) {
        let snapshot = Case.snapshot([Case.dose("Lisinopril", 8), Case.dose("Lisinopril", 20)], at: 6.5)
        #expect(Self.frame(snapshot, hour).isTakeable == isThere, "at \(hour)")
        // From a state too old for the due dose there is none, also before its time.
        let old = Case.snapshot([Case.dose("Lisinopril", 8)], at: 6.5, dosesAsOf: 4)
        #expect(!Self.frame(old, hour).isTakeable)
    }

    @Test("no button while the tap is on its way, or was never answered")
    func buttonAfterTheTap() {
        let dose = Case.dose("Lisinopril", 8)
        let snapshot = Case.snapshot([dose], at: 7.5)
        let tapped = Case.tapped(dose, at: 8)
        #expect(!Self.frame(snapshot, 8.1, tapped).isTakeable && !Self.frame(snapshot, 9, tapped).isTakeable)
        #expect(Self.frame(snapshot, 8.1, Case.tapped(dose, at: 8, answer: .failed)).isTakeable, "not saved: once more")
        var withoutID = dose
        withoutID = WatchSnapshot.Dose(
            id: dose.id, medicationName: dose.medicationName, doseText: "", scheduledAt: dose.scheduledAt, isTaken: false,
            isActionable: true, isInjection: false
        )
        #expect(!Self.frame(Case.snapshot([withoutID], at: 7.5), 8).isTakeable)
    }

    @Test("the first tap asks for another one, under the dose")
    func firstTap() {
        let words = WatchWidgetWords(calendar: Case.calendar)
        let snapshot = Case.snapshot([Case.dose("Lisinopril", 8)], at: 7.5)
        let line = WatchWidgetContent.dose(Self.frame(snapshot, 8), setting: .init(isArmed: true), words: words)
        #expect(line.detail == words.tapAgain && line.name == "Lisinopril")
    }

    // MARK: The card

    @Test("one card per time, from half an hour before to an hour after")
    func windows() {
        let snapshot = Case.snapshot(
            [Case.dose("A", 8, .taken), Case.dose("B", 13), Case.dose("C", 13), Case.dose("D", 20)], at: 12,
            extras: .init(upcomingDoses: [Case.dose("A", 26), Case.dose("A", 32)])
        )
        func hours(_ snapshot: WatchSnapshot, _ now: Double, _ tracker: WatchDoseTracker = .init()) -> [Double] {
            snapshot.doseWindows(after: Case.at(now), tracker: tracker).map { $0.time.timeIntervalSince(Case.at(0)) / 3600 }
        }
        // 32 is past the time this snapshot is trusted to name a dose.
        #expect(hours(snapshot, 12) == [13, 20, 26])
        #expect(hours(snapshot, 14.1) == [20, 26])
        let window = snapshot.doseWindows(after: Case.at(12), tracker: .init())[0].interval
        #expect(window == DateInterval(start: Case.at(12.5), end: Case.at(14)))
        // Tapped here it goes at once, put off it moves.
        let two = Case.snapshot([Case.dose("B", 13)], at: 12)
        #expect(hours(two, 13.1, Case.tapped(Case.dose("B", 13), at: 13)).isEmpty)
        #expect(hours(two, 13.1, Case.tapped(Case.dose("B", 13), .snoozed, at: 13.1)) == [13.6])
        #expect(hours(Case.snapshot([Case.dose("B", 13)], at: 12, extras: .init(disabledModules: ["medications"])), 12).isEmpty)
    }

    @Test("the card names the doses of its time, and a settled one gives way to what the widget says")
    func cardContent() {
        let doses = [Case.dose("A", 12.75), Case.dose("B", 13)]
        let snapshot = Case.snapshot(doses, at: 12)
        func card(_ tracker: WatchDoseTracker = .init()) -> WatchDoseFrame {
            snapshot.doseFrame(at: Case.at(13), for: Case.at(13), calendar: Case.calendar, tracker: tracker)
        }
        #expect(card().dose?.medicationName == "B")
        #expect(Self.frame(snapshot, 13).dose?.medicationName == "A", "while the widget is at the earlier one")
        #expect(card(Case.tapped(doses[1], at: 12.9)).dose?.medicationName == "A")
    }

    // MARK: Taps of an earlier day (#386)

    @Test("a take that was not saved stays after its day, until it is put away", arguments: [
        WatchIntakeStatus.taken, .skipped, .snoozed
    ])
    func notSavedOverMidnight(status: WatchIntakeStatus) {
        let dose = Case.dose("Lisinopril", 20)
        var tracker = WatchDoseTracker()
        tracker.record(
            doseID: dose.id, actionID: "a1", status: status, at: Case.at(20), snoozeMinutes: 30, medicationID: "Lisinopril",
            slot: dose.scheduledAt, dose: dose
        )
        tracker.resolve(WatchAck(id: "a1", outcome: .failed, at: Case.at(44)))
        let morning = Case.snapshot([Case.dose("Zink", 32, .taken)], at: 45)
        tracker.reconcile(with: morning)
        let left = tracker.notSaved(besides: morning.doses)
        #expect(left == (status == .snoozed ? [] : [dose]))
        #expect((Self.frame(morning, 45, tracker).glance == .allDone) == (status == .snoozed))
        // However long nobody looks, it does not go by itself.
        let twoWeeksLater = Case.snapshot([Case.dose("Zink", 368, .taken)], at: 380)
        tracker.reconcile(with: twoWeeksLater)
        #expect(tracker.notSaved(besides: twoWeeksLater.doses) == (status == .snoozed ? [] : [dose]))
        #expect((Self.frame(twoWeeksLater, 380, tracker).glance == .allDone) == (status == .snoozed))
        tracker.forget(doseID: dose.id, now: Case.at(380))
        #expect(tracker.marks.isEmpty)
        #expect(Self.frame(morning, 45, tracker).glance == .allDone)
    }

    @Test("a tap of an earlier day ends once the phone has the dose in its record", arguments: [WatchAckOutcome.failed, nil])
    func recordedOnThePhone(answer: WatchAckOutcome?) {
        let dose = Case.dose("Lisinopril", 20)
        func tracker(_ status: WatchIntakeStatus) -> WatchDoseTracker {
            var tracker = WatchDoseTracker()
            tracker.record(
                doseID: dose.id, actionID: "a1", status: status, at: Case.at(20), snoozeMinutes: 30, medicationID: "Lisinopril",
                slot: dose.scheduledAt, dose: dose
            )
            if let answer { tracker.resolve(WatchAck(id: "a1", outcome: answer, at: Case.at(44))) }
            return tracker
        }
        func morning(_ medication: String, _ slot: Date, taken: Bool) -> WatchSnapshot {
            Case.snapshot([Case.dose("Zink", 32, .taken)], at: 45, extras: .init(settledBefore: [
                .init(dose: .init(medicationID: medication, slot: slot), isTaken: taken)
            ]))
        }
        func ends(_ status: WatchIntakeStatus, with snapshot: WatchSnapshot) -> Bool {
            var tracker = tracker(status)
            tracker.reconcile(with: snapshot)
            #expect((Self.frame(snapshot, 45, tracker).glance == .allDone) == tracker.marks.isEmpty)
            return tracker.marks.isEmpty
        }
        let slot = dose.scheduledAt
        #expect(ends(.taken, with: morning("Lisinopril", slot, taken: true)))
        #expect(ends(.skipped, with: morning("Lisinopril", slot, taken: false)))
        #expect(ends(.skipped, with: morning("Lisinopril", slot, taken: true)))
        #expect(!ends(.taken, with: morning("Lisinopril", slot, taken: false)), "the phone says skipped, the wearer said taken")
        #expect(!ends(.taken, with: morning("Zink", slot, taken: true)))
        #expect(!ends(.taken, with: morning("Lisinopril", Case.at(8), taken: true)))
    }

    @Test("putting a row away draws the widget of a medication without a dose again")
    func putAwayReloads() {
        let dose = Case.dose("Lisinopril", 20)
        let lost = Case.tapped(dose, at: 20, answer: .failed)
        // Another one is lost as well, so the widget for all says the same after.
        var both = lost
        both.record(
            doseID: "z", actionID: "z", status: .taken, at: Case.at(20), snoozeMinutes: 30, medicationID: "Zink",
            slot: Case.at(19), dose: Case.dose("Zink", 19)
        )
        both.resolve(WatchAck(id: "z", outcome: .failed, at: Case.at(21)))
        var after = both
        after.forget(doseID: dose.id, now: Case.at(45))
        #expect(after.marks.count == 1)
        let snapshot = Case.snapshot([Case.dose("Zink", 32, .taken)], at: 45)
        #expect(WatchWidgetReload.dosesChanged(
            from: (snapshot, both), to: (snapshot, after), drawnStamp: snapshot.generatedAt, now: Case.at(45), calendar: Case.calendar
        ))
    }

    @Test("a tap nobody answered is not all done, however old, and can be put away once no answer is to be expected")
    func unansweredOverMidnight() {
        let dose = Case.dose("Lisinopril", 20)
        var tracker = WatchDoseTracker()
        tracker.record(
            doseID: dose.id, actionID: "a1", status: .taken, at: Case.at(20), snoozeMinutes: 30, medicationID: "Lisinopril",
            slot: dose.scheduledAt, dose: dose
        )
        let later = Case.snapshot([Case.dose("Zink", 56, .taken)], at: 60)
        tracker.reconcile(with: later)
        tracker.forget(doseID: dose.id, now: Case.at(60))
        #expect(tracker.unanswered(besides: later.doses) == [dose], "the answer can still come")
        #expect(Self.frame(later, 60, tracker).glance == .unknown)

        let evenLater = Case.snapshot([Case.dose("Zink", 368, .taken)], at: 380)
        tracker.reconcile(with: evenLater)
        #expect(tracker.unanswered(besides: evenLater.doses) == [dose])
        #expect(Self.frame(evenLater, 380, tracker).glance == .unknown)
        // The answer comes after all: the take is in the record, or its row says that it is not.
        for (outcome, isLost) in [(WatchAckOutcome.saved, false), (.failed, true)] {
            var answered = tracker
            answered.resolve(WatchAck(id: "a1", outcome: outcome, at: Case.at(381)))
            answered.reconcile(with: Case.snapshot([Case.dose("Zink", 368, .taken)], at: 382))
            #expect(answered.notSaved(besides: evenLater.doses) == (isLost ? [dose] : []))
            #expect((Self.frame(evenLater, 382, answered).glance == .allDone) != isLost)
        }
        #expect(tracker.canPutAway(doseID: dose.id, now: Case.at(380)))
        tracker.forget(doseID: dose.id, now: Case.at(380))
        #expect(Self.frame(evenLater, 380, tracker).glance == .allDone)
    }
}
