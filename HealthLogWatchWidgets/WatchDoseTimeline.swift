import Foundation
import WidgetKit

// The entries of the dose widget and of its card, from the snapshot, the taps
// and the first tap on "Take". Pure once these are read, so the Watch tests
// build the entries the face gets.

struct NextDoseEntry: TimelineEntry, Sendable {
    /// What the widget says from here on
    /// (``WatchSnapshot/doseGlance(now:calendar:tracker:)``, the phone
    /// widget's rule), counts and pending taps included.
    let frame: WatchDoseFrame
    var setting = WatchDoseSetting()
    /// The dose the "Take" button is for, `nil` without a button.
    var takes: WatchFaceDose?
    /// Whether both taps on it land here. In the card the button opens the
    /// app on the choice for the dose.
    var takesInPlace = true
    /// The iPhone has sent nothing yet, or signed out.
    var isEmpty = false

    var date: Date {
        frame.date
    }

    /// Lifts the widget in the Smart Stack around the dose's slot, before
    /// watchOS 26 brings the card.
    var relevance: TimelineEntryRelevance? {
        TimelineEntryRelevance(score: NextDoseRelevance.relevance(for: frame.dose?.scheduledAt, now: date))
    }
}

/// What the widgets read, taken once per timeline. The two configurations of
/// the widget and the card build their entries here.
struct WatchDoseTimeline {
    var snapshot = WatchSnapshot.placeholder
    var tracker = WatchDoseTracker()
    /// The first tap on "Take", for as long as the button shows it.
    var firstTap = WatchTakeConfirmation.store(window: WatchTakeConfirmation.shownFor)
    var calendar = Calendar.current

    static func stored() -> WatchDoseTimeline {
        WatchDoseTimeline(
            snapshot: WatchSnapshotStore().read() ?? .placeholder, tracker: WatchLocalStore.doses.read() ?? WatchDoseTracker()
        )
    }

    func entries(
        show: WatchDoseSetting.Show = .next, medicationID: String? = nil, takesDirectly: Bool = true, now: Date = Date()
    ) -> [NextDoseEntry] {
        let setting = setting(show: show, medicationID: medicationID)
        let mine = snapshot.showing(medicationID: medicationID, tracker: tracker)
        // #366: every moment something changes has its own entry (a window
        // opens, a dose comes due, midnight, the snapshot's age), and the watch
        // app reloads on a change.
        let frames = mine.snapshot.doseFrames(
            from: now, calendar: calendar, tracker: mine.tracker,
            offsets: [-NextDoseRelevance.leadWindow, NextDoseRelevance.trailWindow]
        )
        return armed(frames.map { entry($0, setting: setting, takesDirectly: takesDirectly && show == .next) }, now: now)
    }

    /// The card's one entry. There is no second one that could take a first
    /// tap back, so its button never waits for another tap here.
    /// `placed` are the settings of the widgets on the Watch.
    func card(for time: Date?, placed: [PlacedWidget] = [], now: Date = Date()) -> NextDoseEntry {
        // The card is drawn before it is shown, and says what holds from then on.
        let now = max(now, time?.addingTimeInterval(-WatchSnapshot.Dose.cardLead) ?? now)
        let frame = time.map { snapshot.doseFrame(at: now, for: $0, calendar: calendar, tracker: tracker) }
            ?? snapshot.doseFrame(at: now, calendar: calendar, tracker: tracker)
        var card = entry(frame, setting: setting(show: .next, medicationID: nil), takesDirectly: Self.cardTakes(placed))
        card.takesInPlace = false
        return card
    }

    /// What the card has to know of a widget it stands in for.
    struct PlacedWidget: Equatable {
        var show = WatchDoseSetting.Show.next
        var takesDirectly = true
    }

    /// The card has no settings of its own and takes the place of the widget,
    /// so "Check off directly" switched off there holds here as well. A widget
    /// set to the count says nothing about the button.
    static func cardTakes(_ placed: [PlacedWidget]) -> Bool {
        let choices = placed.filter { $0.show == .next }.map(\.takesDirectly)
        return choices.isEmpty || choices.contains(true)
    }

    private func setting(show: WatchDoseSetting.Show, medicationID: String?) -> WatchDoseSetting {
        var setting = WatchDoseSetting(show: show)
        if !snapshot.isModuleOn(WatchSnapshot.medicationsModule) {
            setting.replacement = .moduleOff
        } else if let medicationID {
            switch snapshot.medication(medicationID) {
            case let .known(name): setting.medication = name
            case .gone: setting.replacement = .medicationGone
            // Its doses are not here either, so nothing is claimed.
            case .unknown: break
            }
        }
        return setting
    }

    private func entry(_ frame: WatchDoseFrame, setting: WatchDoseSetting, takesDirectly: Bool) -> NextDoseEntry {
        let takes = takesDirectly && setting.replacement == nil && frame.isTakeable ? frame.dose.flatMap(WatchFaceDose.init) : nil
        return NextDoseEntry(frame: frame, setting: setting, takes: takes, isEmpty: snapshot.isCleared)
    }

    /// Lets the button wait for the second tap, and go back after a while.
    private func armed(_ entries: [NextDoseEntry], now: Date) -> [NextDoseEntry] {
        guard let first = entries.first, let dose = first.takes, let tap = firstTap.read(now: now),
              tap.medicationId == dose.medicationID, abs(tap.scheduledAt.timeIntervalSince(dose.slot)) < 1 else { return entries }
        var waiting = first
        waiting.setting.isArmed = true
        let revert = max(tap.armedAt.addingTimeInterval(WatchTakeConfirmation.shownFor), now.addingTimeInterval(1))
        var after = NextDoseEntry(frame: first.frame.dated(revert), setting: first.setting, takes: dose)
        after.isEmpty = first.isEmpty
        return [waiting, after] + entries.dropFirst().filter { $0.date > revert }
    }
}
