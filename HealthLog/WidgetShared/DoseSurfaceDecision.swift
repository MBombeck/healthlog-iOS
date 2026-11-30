import Foundation

// What the extensions show for a dose, decided against the shared state
// (snapshot, tap outcome, resolved-dose ledger) in one place per surface, so
// no widget family and no Live Activity region reads "due" on its own.

/// **The one decision every family of the next-dose widget renders.**
///
/// The Home-screen sizes already swapped the button for "Recorded" once a tap
/// or the confirmation push had settled the dose; the Lock-Screen families
/// read the snapshot alone and kept saying "due at".
public enum NextDosePresentation: Equatable, Sendable {
    /// The snapshot is too old to vouch for anything: "open the app".
    case stale
    /// No open dose.
    case empty
    /// The dose is open. `notSaved`: the last tap on it saved nothing.
    case open(notSaved: Bool)
    /// The dose is settled (`queued`: it waits in the outbox). No due line,
    /// no action.
    case settled(queued: Bool)

    public var isSettled: Bool {
        if case .settled = self { true } else { false }
    }

    public static func decide(
        isStale: Bool,
        hasDose: Bool,
        outcome: WidgetDoseOutcomeStore.Kind?
    ) -> NextDosePresentation {
        if isStale { return .stale }
        guard hasDose else { return .empty }
        switch outcome {
        case .recorded: return .settled(queued: false)
        case .queued: return .settled(queued: true)
        case .notSaved: return .open(notSaved: true)
        case nil: return .open(notSaved: false)
        }
    }

    /// The outcome of `dose`: `.recorded` when the ledger knows its slot as
    /// settled since the snapshot was written (#189 (1)), else what the last
    /// tap did.
    public static func outcome(
        dose: WidgetSnapshot.NextDose?,
        snapshotGeneratedAt: Date,
        ledger: [ResolvedDose],
        tap: WidgetDoseOutcomeStore.Kind?
    ) -> WidgetDoseOutcomeStore.Kind? {
        if let dose, ledger.resolvedTaken(
            medicationId: dose.medicationId,
            slotAt: dose.scheduledAt,
            recordedAfter: snapshotGeneratedAt
        ) != nil {
            return .recorded
        }
        return tap
    }
}

public extension [ResolvedDose] {
    /// The ledger's word on one slot: `nil` when it does not know it, `true`
    /// for a take, `false` for a skip. Same match as
    /// `ResolvedDoseLedger.contains` (medication, slot within the drift
    /// tolerance, optionally newer than the state it is held against); the
    /// latest entry speaks.
    func resolvedTaken(medicationId: String, slotAt: Date, recordedAfter: Date? = nil) -> Bool? {
        filter { dose in
            dose.medicationId == medicationId
                && abs(dose.slotAt.timeIntervalSince(slotAt)) <= ResolvedReminderPlan.driftTolerance
                && recordedAfter.map { dose.recordedAt > $0 } ?? true
        }
        .max { $0.recordedAt < $1.recordedAt }?
        .wasTaken
    }
}
