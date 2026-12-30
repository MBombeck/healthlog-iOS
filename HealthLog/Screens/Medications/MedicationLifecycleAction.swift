import SwiftUI

/// **Pause, resume, end and start, one way for every surface.**
///
/// The edit sheet's lifecycle section and the menu in the bar of the
/// medication page offer the same actions, by the same rule, with the same
/// words and the same question before "End" (server 1.50.0, #205: the
/// web's detail page has them in its header menu). Which ones a medication
/// offers comes from the server's `canEndCourse` / `canStartCourse`
/// (``Medication/offersEndCourse``, ``Medication/offersCourseStart``).
enum MedicationLifecycleAction: String, CaseIterable, Identifiable, Sendable {
    /// Flips `active` off; the server stamps `pausedAt`. A pause does not
    /// count as missed.
    case pause
    /// Ends the running course, after the question.
    case end
    /// Starts a new course on a server that allows it.
    case start
    /// Flips `active` back on.
    case reactivate

    var id: String {
        rawValue
    }

    /// The actions this medication offers, in the order they are shown. An
    /// ended course offers no pause and no resume, whatever its switch says
    /// (#230); a new course is still offered where the server allows one.
    static func offered(for medication: Medication) -> [MedicationLifecycleAction] {
        if medication.courseHasEnded { return medication.offersCourseStart ? [.start] : [] }
        guard medication.active else { return [.reactivate] }
        var actions: [MedicationLifecycleAction] = [.pause]
        if medication.offersEndCourse { actions.append(.end) }
        if medication.offersCourseStart { actions.append(.start) }
        return actions
    }

    var titleKey: String {
        switch self {
        case .pause: "med.lifecycle.pause"
        case .end: "med.lifecycle.end"
        case .start: "med.lifecycle.start"
        case .reactivate: "med.lifecycle.reactivate"
        }
    }

    var title: LocalizedStringKey {
        LocalizedStringKey(titleKey)
    }

    var icon: String {
        switch self {
        case .pause: "pause.fill"
        case .end: "stop.fill"
        case .start, .reactivate: "play.fill"
        }
    }

    /// "End" asks first (``MedicationEndQuestion``);
    /// the others act at once and can be taken back by their opposite.
    var asksFirst: Bool {
        self == .end
    }

    /// The store write behind the action.
    @MainActor
    func run(on store: MedicationsStore, medicationID: String) async -> MedicationsStore.WriteOutcome {
        switch self {
        case .pause: await store.pauseMedication(id: medicationID)
        case .end: await store.endMedication(id: medicationID)
        case .start: await store.startCourse(id: medicationID)
        case .reactivate: await store.reactivateMedication(id: medicationID)
        }
    }
}

/// The one question before a course is ended: its words, with the
/// consequence the server applies (an end now, or a last day today on an
/// older server). The edit sheet and the medication page both ask it through
/// `hlConfirmDestructive` with these texts.
struct MedicationEndQuestion {
    let medication: Medication

    var title: Text {
        Text("med.lifecycle.end.confirm.title")
    }

    var message: Text {
        medication.serverEndsCourseNow
            ? Text("med.lifecycle.end.confirm.message.now")
            : Text("med.lifecycle.end.confirm.message")
    }

    /// Asked from a form with unsaved input, the one question also says that
    /// the input goes.
    func message(discardingInput: Bool) -> Text {
        discardingInput ? Text("\(message)\n\n\(Text("form.discard.confirm.message"))") : message
    }

    var confirm: Text {
        Text(String(localized: "med.lifecycle.end.confirm.cta"))
    }

    var cancel: Text {
        Text(String(localized: "med.lifecycle.end.confirm.cancel"))
    }
}
