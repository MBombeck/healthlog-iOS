import Foundation

/// The wording of "next dose" in the medication page's hero (server 1.50.0,
/// #205). Split from `MedicationDetailScreen+Sections.swift` for its
/// length budget.
extension MedicationHeroSection {
    /// How the "next dose" value reads.
    enum NextWording: Equatable, Sendable {
        /// The slot's day and time, nothing else.
        case plain
        /// The slot's window is open: due, not overdue.
        case due
        /// The slot's window has closed and the dose can still be taken.
        case overdue
    }

    /// **Overdue is the server's word, never `nextDueAt < now`.**
    ///
    /// Since server #1641 one rule calls a dose overdue: past its on-time
    /// window (`overdueSince`), before its miss cutoff (`missedAfter`),
    /// nothing recorded. Two fields carry it, and the hero reads them in
    /// this order:
    ///
    /// 1. The resolved dose for this very slot
    ///    (`complianceDisplay.currentDose`): its `state`, moved along its
    ///    own instants like the web's `liveDoseState`, so a page that has
    ///    stood open turns from due to overdue on time.
    /// 2. Without one (the block not read yet, a dose about another slot):
    ///    the medication's own slot. `nextDueAt` behind with
    ///    `nextDueOverdue` is overdue; behind without the flag the dose is
    ///    inside its on-time window, which is "due now", not "still to
    ///    come" and not overdue.
    ///
    /// A slot that lies ahead, and one neither field speaks for (the local
    /// recurrence rule), is the plain day and time. The web's card shows no
    /// overdue line while its pill is `in_window` (`medication-card.tsx`);
    /// this is the same rule.
    nonisolated static func nextWording(
        slot: Date,
        medication: Medication,
        currentDose: ComplianceCurrentDose?,
        now: Date
    ) -> NextWording {
        if let dose = currentDose, let target = dose.targetAt, isSameSlot(target, slot) {
            switch livePhase(dose, now: now) {
            case .due: return .due
            case .overdue: return .overdue
            default: return .plain
            }
        }
        guard slot <= now, let due = medication.nextDueAt, isSameSlot(due, slot) else { return .plain }
        return medication.hasOpenOverdueDose ? .overdue : .due
    }

    /// Slot identity across two reads; never a judgement about lateness.
    private nonisolated static func isSameSlot(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) <= 60
    }

    /// The resolved dose's phase at `now`: an open dose (`upcoming`, `due`,
    /// `overdue` on the wire) moves along the three instants the server
    /// sent, by the server's own ladder (`openDoseStateAt`); a recorded or
    /// missed one, and one without all three instants, keeps the server's
    /// word. `nil` for a word this build does not know.
    nonisolated static func livePhase(_ dose: ComplianceCurrentDose, now: Date) -> MedicationDosePhase? {
        guard let resolved = MedicationDosePhase(wire: dose.state, takenLate: dose.takenLate) else { return nil }
        guard resolved.isUpcomingOrDue,
              let dueAt = dose.dueAt, let overdueSince = dose.overdueSince, let missedAfter = dose.missedAfter else { return resolved }
        if now > missedAfter { return .missed }
        if now < dueAt { return .pending }
        return now <= overdueSince ? .due : .overdue
    }

    /// "heute, 20:00", "Fällig, 08:00", "Überfällig, gestern, 22:00". A
    /// due or overdue slot of today names its time alone, like the web's
    /// overdue line.
    nonisolated static func nextLine(_ slot: Date, wording: NextWording, now: Date, calendar: Calendar = .current) -> String {
        let when = wording != .plain && calendar.isDate(slot, inSameDayAs: now)
            ? HLTimeFormat.time(slot)
            : MedicationCard.relativeDateTime(slot, now: now)
        // The state's word is the one every dose surface uses (#191).
        return switch wording {
        case .plain: when
        case .due: String(format: "%@, %@", MedicationDosePhase.due.title, when)
        case .overdue: String(format: "%@, %@", MedicationDosePhase.overdue.title, when)
        }
    }
}
