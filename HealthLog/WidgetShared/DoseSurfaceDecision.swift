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

/// **The one next dose of every surface that reads the snapshot.** The
/// widget named the evening dose while the control "Next dose taken" still
/// booked the morning's: it read `nextDose` alone, whatever had become of it.
public extension WidgetSnapshot {
    /// What is known of `dose` since this snapshot was written.
    func outcome(
        of dose: NextDose?,
        ledger: [ResolvedDose],
        tap: WidgetDoseOutcomeStore.Outcome?,
        now: Date
    ) -> WidgetDoseOutcomeStore.Kind? {
        NextDosePresentation.outcome(
            dose: dose,
            snapshotGeneratedAt: generatedAt,
            ledger: ledger,
            tap: WidgetDoseOutcomeStore.applicableKind(tap, to: dose, snapshotGeneratedAt: generatedAt, now: now)
        )
    }

    /// The dose to name at `date`, by what is known at `now`: the soonest due
    /// one nobody took care of, else one that is overdue. A settled dose with
    /// nothing after it stays while it would be due, so its "saved" line still
    /// shows; it is never overdue.
    func doseToName(
        at date: Date,
        now: Date,
        ledger: [ResolvedDose],
        tap: WidgetDoseOutcomeStore.Outcome?
    ) -> NextDose? {
        surfacedDose(at: date) { outcome(of: $0, ledger: ledger, tap: tap, now: now)?.settlesDose ?? false }
            ?? surfacedDose(at: date).flatMap { $0.isDue(at: date) ? $0 : nil }
    }
}

/// What every dose surface that reads the snapshot says at one moment
/// (#368): the dose widget, "My overview" and the control. The Watch
/// decides in the same order (`WatchSnapshot.doseGlance`).
public struct DoseMoment: Equatable, Sendable {
    public enum Glance: Equatable, Sendable {
        /// The snapshot is too old, or a dose has come due since it was
        /// written and nobody can say whether it was taken: "open the app".
        case unknown
        /// This dose is named. ``DoseMoment/outcome`` says whether a tap took
        /// care of it.
        case dose(WidgetSnapshot.NextDose)
        /// None is to be named, but one of today (or of the last hours before
        /// midnight) is neither taken nor skipped.
        case stillOpen
        /// No such dose is open. Only then may a
        /// surface say that nothing is due.
        case nothing
    }

    public let glance: Glance
    /// What a tap did to the named dose.
    public var outcome: WidgetDoseOutcomeStore.Kind?
    /// The open doses at the time of the named one, that one first.
    public var together: [WidgetSnapshot.NextDose] = []
    /// A dose of today that is not among ``together`` has had its time and is
    /// open.
    public var isAnotherOpen = false
    /// The next dose with a reminder, while none is named.
    public var ahead: WidgetSnapshot.NextDose?

    public var dose: WidgetSnapshot.NextDose? {
        if case let .dose(dose) = glance { dose } else { nil }
    }

    var presentation: NextDosePresentation {
        .decide(isStale: glance == .unknown, hasDose: dose != nil, outcome: outcome)
    }
}

public extension WidgetSnapshot {
    /// Every dose this snapshot knows of that was neither taken nor skipped
    /// when it was written, with and without reminders, each slot once. The
    /// ones the widget names come first: a tap on them is found by their slot.
    var knownDoses: [NextDose] {
        let detail = doseDetail
        var doses: [NextDose] = []
        for dose in [nextDose].compactMap(\.self) + (detail?.open ?? []) + upcomingDoses + (detail?.quiet ?? [])
            + (detail?.unresolved ?? [])
            where !doses.contains(where: { $0.isSameSlot(as: dose) })
        {
            doses.append(dose)
        }
        return doses
    }

    /// The one rule for `date`, by what is known at `now`.
    ///
    /// A dose of that day whose time has come is never passed over, nor one of
    /// the last hours before midnight. The state
    /// of one this snapshot is too old for (``WidgetTimelinePolicy/dueSnapshotMaxLead``)
    /// is not known, however long ago it was due: after three hours the widget
    /// used to forget it and say "nothing due".
    func doseMoment(
        at date: Date, now: Date, ledger: [ResolvedDose], tap: WidgetDoseOutcomeStore.Outcome?, calendar: Calendar = .current
    ) -> DoseMoment {
        let isUntrusted: (NextDose) -> Bool = {
            WidgetTimelinePolicy.isNextDoseUntrusted(generatedAt: self.generatedAt, scheduledAt: $0.scheduledAt, now: date)
        }
        let settled: (NextDose) -> Bool = {
            self.outcome(of: $0, ledger: ledger, tap: tap, now: now)?.settlesDose ?? false
        }
        // A late dose does not end at midnight, and one of a week not for days.
        let come = knownDoses.filter {
            $0.scheduledAt <= date && !settled($0)
                && (calendar.isDate($0.scheduledAt, inSameDayAs: date) || date <= $0.countsPastMidnightUntil)
        }
        guard !WidgetTimelinePolicy.isNextDoseStale(generatedAt: generatedAt, now: date), !come.contains(where: isUntrusted) else {
            return DoseMoment(glance: .unknown)
        }
        guard let dose = doseToName(at: date, now: now, ledger: ledger, tap: tap) else {
            return DoseMoment(
                glance: come.isEmpty ? .nothing : .stillOpen, isAnotherOpen: !come.isEmpty, ahead: doseAhead(of: date, settled: settled)
            )
        }
        // One with a longer grace is named past midnight and is not of this day.
        guard settled(dose) || !isUntrusted(dose) else { return DoseMoment(glance: .unknown) }
        let together = dosesTogether(with: dose, settled: settled)
        return DoseMoment(
            glance: .dose(dose), outcome: outcome(of: dose, ledger: ledger, tap: tap, now: now), together: together,
            isAnotherOpen: come.contains { other in !together.contains { $0.isSameSlot(as: other) } }
        )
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
