import Foundation
import Testing

/// **#368, #320 — the entries the face and the card get, and the two taps
/// of "Take".** Built as the widget builds them: the snapshot, the taps and
/// the first tap in, the entries out.
@Suite("Watch dose widget: entries, card and the two taps (#368, #320)")
struct WatchDoseTimelineTests {
    private typealias Case = WatchDoseCase

    private static let extras = WatchSnapshotExtras(medications: [.init(id: "A", name: "A"), .init(id: "B", name: "B")])
    private static let words = WatchWidgetWords(calendar: Case.calendar)

    /// A place for the first tap of this test alone.
    private static func firstTap(_ url: URL, _ window: TimeInterval = WatchTakeConfirmation.shownFor) -> WidgetPendingConfirmStore {
        WidgetPendingConfirmStore(url: url, window: window)
    }

    private static func newURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("first-tap-\(UUID().uuidString).json")
    }

    private static func timeline(
        _ snapshot: WatchSnapshot, _ tracker: WatchDoseTracker = .init(), firstTap url: URL? = nil
    ) -> WatchDoseTimeline {
        WatchDoseTimeline(snapshot: snapshot, tracker: tracker, firstTap: firstTap(url ?? newURL()), calendar: Case.calendar)
    }

    // MARK: One medication

    /// B tapped a moment ago, and the widget for A said "Open iPhone app".
    @Test(
        "a tap on another medication changes nothing in a widget set to one",
        arguments: [nil, .failed, .saved, .queued] as [WatchAckOutcome?]
    )
    func otherMedicationTapped(answer: WatchAckOutcome?) {
        let other = Case.dose("B", 13)
        let snapshot = Case.snapshot([Case.dose("A", 8, .taken), other], at: 12.9, extras: Self.extras)
        for (status, minutes) in [(WatchIntakeStatus.taken, 1.0), (.taken, 30), (.skipped, 1), (.snoozed, 1)] {
            let timeline = Self.timeline(snapshot, Case.tapped(other, status, at: 13, answer: answer))
            let now = Case.at(13 + minutes / 60)
            let mine = timeline.entries(medicationID: "A", now: now)[0]
            #expect(mine.frame.glance == .allDone, "\(status), \(minutes) minutes")
            #expect(!mine.frame.isSending && !mine.frame.isUnsure)
            let line = WatchWidgetContent.dose(mine.frame, setting: mine.setting, words: Self.words)
            #expect(line.headline == .message(Self.words.taken) && line.detail == "A")
            // The one for B, and the one for all, still say what became of the tap.
            for id in [nil, "B"] {
                let isOpen = answer == .failed || status == .snoozed
                let isAnswered = answer != nil
                let glance = timeline.entries(medicationID: id, now: now)[0].frame.glance
                let expected: WatchSnapshot.DoseGlance = isAnswered ? .allDone : minutes < 15 ? .sending : .unknown
                if isOpen { #expect(glance != .allDone && glance != .sending) } else { #expect(glance == expected) }
            }
        }
    }

    @Test("a tap of an earlier day speaks in the widget of its own medication alone", arguments: [nil, .failed] as [WatchAckOutcome?])
    func earlierTapOfAnother(answer: WatchAckOutcome?) {
        let morning = Case.snapshot([Case.dose("A", 32, .taken), Case.dose("B", 32, .taken)], at: 33, extras: Self.extras)
        let timeline = Self.timeline(morning, Case.tapped(Case.dose("B", 20), at: 20, answer: answer))
        func glance(_ id: String?) -> WatchSnapshot.DoseGlance {
            timeline.entries(medicationID: id, now: Case.at(33))[0].frame.glance
        }
        #expect(glance("A") == .allDone && glance("B") == .unknown && glance(nil) == .unknown)
        // From an older build, without its medication: nobody can say whose it was.
        var unnamed = WatchDoseTracker()
        let dose = WatchSnapshot.Dose(
            id: "x", medicationName: "?", doseText: "", scheduledAt: Case.at(20), isTaken: false, isActionable: true, isInjection: false
        )
        unnamed.record(doseID: "x", actionID: "a1", status: .taken, at: Case.at(20), snoozeMinutes: 30, dose: dose)
        #expect(Self.timeline(morning, unnamed).entries(medicationID: "A", now: Case.at(33))[0].frame.glance == .unknown)
    }

    @Test("a change only a widget set to one medication shows is drawn as well")
    func reloadForOneMedication() {
        func changed(
            _ before: [WatchSnapshot.Dose], _ after: [WatchSnapshot.Dose], extras: WatchSnapshotExtras = Self.extras
        ) -> Bool {
            WatchWidgetReload.dosesChanged(
                from: (Case.snapshot(before, at: 14, extras: Self.extras), .init()),
                to: (Case.snapshot(after, at: 14.1, extras: extras), .init()),
                drawnStamp: Case.at(14), now: Case.at(14.1), calendar: Case.calendar
            )
        }
        let open = [Case.dose("A", 8), Case.dose("B", 8)]
        // "Still open", 0 of 2, before and after: only the widget for A differs.
        #expect(changed(open, [Case.dose("A", 8, .skipped), Case.dose("B", 8)]))
        #expect(!changed(open, open))
        #expect(changed(open, open, extras: .init(medications: [.init(id: "A", name: "A")])), "one is gone from the account")
        #expect(changed(open, open, extras: .init(medications: Self.extras.medications, disabledModules: ["medications"])))
    }

    // MARK: The two taps

    @Test("the first tap shows for a while, then the button goes back by itself")
    func armedAndBack() throws {
        let url = Self.newURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let timeline = Self.timeline(Case.snapshot([Case.dose("A", 8), Case.dose("A", 20)], at: 7.5), firstTap: url)
        let now = Case.at(8)
        let dose = try #require(timeline.entries(now: now)[0].takes)
        #expect(!timeline.entries(now: now)[0].setting.isArmed)
        try timeline.firstTap.arm(medicationId: dose.medicationID, scheduledFor: dose.slot, now: now)

        let entries = timeline.entries(now: now.addingTimeInterval(1))
        #expect(entries[0].setting.isArmed && entries[0].takes == dose)
        #expect(WatchWidgetContent.dose(entries[0].frame, setting: entries[0].setting, words: Self.words).detail == Self.words.tapAgain)
        #expect(!entries[1].setting.isArmed && entries[1].takes == dose)
        #expect(entries[1].date == now.addingTimeInterval(WatchTakeConfirmation.shownFor))
        #expect(entries.dropFirst().allSatisfy { !$0.setting.isArmed })
        #expect(entries.map(\.date) == entries.map(\.date).sorted())
        #expect(!timeline.entries(now: now.addingTimeInterval(9))[0].setting.isArmed)
        // Set to show no button, or on another dose, nothing waits.
        #expect(!timeline.entries(takesDirectly: false, now: now)[0].setting.isArmed)
        #expect(timeline.entries(show: .taken, now: now)[0].takes == nil)
        try timeline.firstTap.arm(medicationId: dose.medicationID, scheduledFor: Case.at(20), now: now)
        #expect(!timeline.entries(now: now)[0].setting.isArmed)
    }

    /// The way of the second tap in the app: the first one is used up, the
    /// dose goes the way of every tap, and is not sent when it is chosen.
    @Test("the second tap takes the dose once, however often it arrives")
    func takenOnce() throws {
        let url = Self.newURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = Self.firstTap(url, WatchTakeConfirmation.countsFor)
        let snapshot = Case.snapshot([Case.dose("A", 8)], at: 7.5)
        let face = try #require(WatchFaceDose(snapshot.doses[0]))
        var tracker = WatchDoseTracker()
        var sent = 0
        func tap(_ seconds: TimeInterval) -> WatchTakeConfirmation.SecondTap {
            let now = Case.at(8).addingTimeInterval(seconds)
            let result = WatchTakeConfirmation.secondTap(on: face, isSignedIn: true, first: first, now: now)
            if result == .take, let dose = tracker.doseToSend(for: face.dose, in: snapshot, now: now) {
                sent += 1
                tracker.record(
                    doseID: dose.id, actionID: "a\(sent)", status: .taken, at: now, snoozeMinutes: 30, medicationID: dose.medicationID,
                    slot: dose.scheduledAt, dose: dose
                )
            }
            return result
        }
        #expect(tap(0) == .askAgain && sent == 0, "no take without a first tap")
        #expect(tap(3) == .take && sent == 1)
        #expect(tap(3.1) == .askAgain && tap(3.2) == .take && sent == 1, "delivered twice, sent once")
        #expect(Self.timeline(snapshot, tracker).entries(now: Case.at(8.01))[0].takes == nil)
    }

    @Test("too late, for another dose, or signed out, the second tap takes nothing")
    func secondTapRefused() throws {
        let url = Self.newURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let first = Self.firstTap(url, WatchTakeConfirmation.countsFor)
        let now = Case.at(8)
        let face = WatchFaceDose(id: "x", medicationID: "A", name: "A", slot: now)
        func tap(_ face: WatchFaceDose, isSignedIn: Bool = true, after seconds: TimeInterval) -> WatchTakeConfirmation.SecondTap {
            WatchTakeConfirmation.secondTap(on: face, isSignedIn: isSignedIn, first: first, now: now.addingTimeInterval(seconds))
        }
        try first.arm(medicationId: "A", scheduledFor: now, now: now)
        #expect(tap(face, after: WatchTakeConfirmation.countsFor + 1) == .askAgain)
        #expect(tap(face, after: WatchTakeConfirmation.countsFor + 5) == .take, "the late tap counts as a first one")

        try first.arm(medicationId: "A", scheduledFor: now, now: now)
        #expect(tap(.init(id: "y", medicationID: "A", name: "A", slot: Case.at(20)), after: 2) == .askAgain)
        try first.arm(medicationId: "B", scheduledFor: now, now: now)
        #expect(tap(face, after: 2) == .askAgain)

        try first.arm(medicationId: "A", scheduledFor: now, now: now)
        #expect(tap(face, isSignedIn: false, after: 2) == .nothing)
        #expect(first.read(now: now) == nil, "nothing waits for the next account")
        #expect(Self.timeline(.placeholder).entries(now: now)[0].takes == nil)
        #expect(Self.timeline(.placeholder).card(for: now, now: now).takes == nil)
    }

    // MARK: The card

    @Test("the card never waits for a second tap, its button opens the app on the choice")
    func cardButton() throws {
        let url = Self.newURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let timeline = Self.timeline(Case.snapshot([Case.dose("A", 8)], at: 7), firstTap: url)
        try timeline.firstTap.arm(medicationId: "A", scheduledFor: Case.at(8), now: Case.at(8))
        let card = timeline.card(for: Case.at(8), now: Case.at(8))
        #expect(card.takes != nil && !card.takesInPlace && !card.setting.isArmed)
        #expect(timeline.entries(now: Case.at(8))[0].setting.isArmed && timeline.entries(now: Case.at(8))[0].takesInPlace)
    }

    @Test("the card has no button once every widget is set to have none")
    func cardFollowsTheWidget() {
        typealias Placed = WatchDoseTimeline.PlacedWidget
        let timeline = Self.timeline(Case.snapshot([Case.dose("A", 8)], at: 7))
        func hasButton(_ placed: [Placed]) -> Bool {
            timeline.card(for: Case.at(8), placed: placed, now: Case.at(8)).takes != nil
        }
        let on = Placed(), off = Placed(takesDirectly: false)
        #expect(hasButton([]) && hasButton([on]) && hasButton([off, on]))
        #expect(!hasButton([off]) && !hasButton([off, off]))
        // A widget set to the count has no button to switch off.
        #expect(hasButton([Placed(show: .taken, takesDirectly: false)]))
        #expect(!hasButton([Placed(show: .taken), off]))
    }

    /// Drawn at 07:30 and still there at 08:59: what it says holds for both.
    @Test("the card names a state that is too old at the time of the dose as old from the start")
    func cardAges() {
        let doses = [Case.dose("A", 8), Case.dose("B", 8)]
        for (asOf, isOld) in [(5.9, true), (6.1, false)] {
            let timeline = Self.timeline(Case.snapshot(doses, at: 7, dosesAsOf: asOf))
            for hour in [6, 7.5, 8, 8.9] {
                let card = timeline.card(for: Case.at(8), now: Case.at(hour))
                let line = WatchWidgetContent.dose(card.frame, setting: card.setting, words: Self.words)
                #expect((card.frame.remembered != nil) == isOld, "from \(asOf), at \(hour)")
                #expect((line.oldState != nil) == isOld)
                #expect(card.frame.group.map(\.medicationName) == ["A", "B"])
                if isOld { #expect(card.takes == nil) }
            }
        }
        // One dose alone has the button only while its state is fresh enough.
        let one = [Case.dose("A", 8)]
        #expect(Self.timeline(Case.snapshot(one, at: 7, dosesAsOf: 5.9)).card(for: Case.at(8), now: Case.at(7)).takes == nil)
        #expect(Self.timeline(Case.snapshot(one, at: 7, dosesAsOf: 6.1)).card(for: Case.at(8), now: Case.at(7)).takes != nil)
    }
}
