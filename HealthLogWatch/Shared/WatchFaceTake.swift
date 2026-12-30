import Foundation

// The "Take" button on the watch face (#320): the dose it stands for and
// what its two taps do. Foundation only, so the rules are tested without a
// widget. The intents are in `WatchDoseIntents.swift`.

/// The dose a button on the watch face stands for.
struct WatchFaceDose: Sendable, Equatable {
    let id: String
    let medicationID: String
    let name: String
    let slot: Date

    init(id: String, medicationID: String, name: String, slot: Date) {
        self.id = id
        self.medicationID = medicationID
        self.name = name
        self.slot = slot
    }

    /// `nil` for a dose the phone did not name a medication for: nothing could
    /// tell it from another one later.
    init?(_ dose: WatchSnapshot.Dose) {
        guard let medicationID = dose.medicationID else { return nil }
        self.init(id: dose.id, medicationID: medicationID, name: dose.medicationName, slot: dose.scheduledAt)
    }

    /// As it stands in the list of the Watch app.
    var dose: WatchSnapshot.Dose {
        WatchSnapshot.Dose(
            id: id, medicationName: name, doseText: "", scheduledAt: slot, isTaken: false, isActionable: true, isInjection: false,
            medicationID: medicationID
        )
    }
}

/// The first tap, kept beside the snapshot in the Watch's own App Group, and
/// what the second one makes of it.
enum WatchTakeConfirmation {
    /// How long the button shows that it waits for the second tap.
    static let shownFor: TimeInterval = 8
    /// How long a second tap still counts. Longer than it is shown: the
    /// system may start the app first.
    static let countsFor: TimeInterval = 30

    static func store(window: TimeInterval) -> WidgetPendingConfirmStore {
        WidgetPendingConfirmStore(window: window)
    }

    enum SecondTap: Equatable {
        /// The dose is taken now.
        case take
        /// Too late for the first tap, or for another dose: it counts as a
        /// first one.
        case askAgain
        /// Signed out, there is nothing to take.
        case nothing
    }

    /// Uses the first tap up, so it confirms one take at most.
    static func secondTap(
        on face: WatchFaceDose, isSignedIn: Bool, first: WidgetPendingConfirmStore = store(window: countsFor), now: Date = .now
    ) -> SecondTap {
        let isConfirmed = first.armed(for: face.medicationID, scheduledFor: face.slot, now: now)
        first.clear()
        guard isSignedIn else { return .nothing }
        if isConfirmed { return .take }
        try? first.arm(medicationId: face.medicationID, scheduledFor: face.slot, now: now)
        return .askAgain
    }
}
