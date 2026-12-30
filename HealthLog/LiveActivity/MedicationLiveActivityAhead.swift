import Foundation

/// **#321: the Live Activity of the next dose, handed to iOS ahead of time.**
///
/// The app starts an Activity only while a process of it runs. Without a relay
/// that starts one from the server, a dose that came due while the app was
/// suspended stood on no Lock Screen until the next open. ActivityKit takes a
/// start date since iOS 26, so the app hands it the one dose that comes next:
/// iOS starts that Activity at the planned time, with or without the app.
///
/// Exactly one is planned: scheduled Activities count towards the limit of
/// running ones. Everything here is pure; the ActivityKit half is
/// `MedicationLiveActivityController+Ahead.swift`.
extension MedicationLiveActivityPlan {
    /// How far ahead a dose is planned. Longer than a day, so the dose of a
    /// daily medication taken a little early still plans tomorrow's; short
    /// enough that a plan changed elsewhere while the app never ran does not
    /// start an Activity weeks later.
    static let aheadHorizon: TimeInterval = 36 * 60 * 60

    /// What the pass around the store hands to the controller.
    struct Ahead: Equatable {
        /// The dose to hand to iOS; `nil` when none is due in the horizon.
        var next: DoseActivity?
        /// The dose that owns the Lock Screen now, if any.
        var surfaced: DoseActivity?
        /// Every open dose inside the horizon. A pass that may only remove
        /// keeps a planned Activity as long as its dose stands here.
        var open: [DoseActivity] = []
        /// `false` on a wake without a confirmed dose state: such a pass may
        /// take a planned Activity back but plans none.
        var mayPlan = true
        /// Which pass read the store for this (``MedicationAheadPlanner/begin()``).
        var pass: UInt64 = 0
    }

    /// The open doses after `now` within ``aheadHorizon``, earliest first, by
    /// the gates of ``doseToSurface(medications:intakes:now:calendar:isLiveActivityEnabled:serverDoseState:)``
    /// and of the local reminder (``MedicationReminderDeliveryPolicy/plansLocalReminder(for:)``):
    /// an Activity never announces a dose the phone does not remind of.
    ///
    /// - A slot taken or skipped ahead of time is left out, read from today's
    ///   rows and from the slots the planners know on other days.
    /// - Nothing is planned before the instant the server names as next due.
    ///   The local rule can see an earlier slot of a rolling plan; a wrong time
    ///   on the Lock Screen is worse than none. A rule the app reads only in
    ///   part plans none at all.
    /// - The dose is counted in the account's zone, the local reminder rings in
    ///   the device's. While the two clocks differ nothing is planned: the
    ///   Activity would come hours away from the reminder, at night even.
    static func openDosesAhead(
        medications: [Medication],
        intakes: [MedicationIntake],
        resolvedSlots: [MedicationReminderCompletion.ResolvedSlot] = [],
        now: Date,
        calendar: Calendar = .current,
        deviceTimeZone: TimeZone,
        isLiveActivityEnabled: (String) -> Bool = { _ in true }
    ) -> [DoseActivity] {
        let horizon = now.addingTimeInterval(aheadHorizon)
        var doses: [DoseActivity] = []
        for medication in medications
            where MedicationReminderDeliveryPolicy.plansLocalReminder(for: medication)
            && medication.offersIntakeActions
            && !medication.asNeeded
            && isLiveActivityEnabled(medication.id)
        {
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: calendar.timeZone, now: now)
            let earliest = medication.nextDueAt.map { max($0.addingTimeInterval(-slotTolerance), now) } ?? now
            for entry in medication.schedule.entries where entry.unreadRule == nil {
                for occurrence in MedicationRecurrenceEngine.occurrences(in: now ... horizon, entry: entry, context: context)
                    where occurrence.at > now && occurrence.at >= earliest
                    && deviceTimeZone.secondsFromGMT(for: occurrence.at) == calendar.timeZone.secondsFromGMT(for: occurrence.at)
                    && isOwed(fire: occurrence.at, medication: medication)
                    && !isResolved(
                        medicationId: medication.id, scheduledFor: occurrence.at, intakes: intakes, calendar: calendar
                    )
                    && !MedicationReminderCompletion.occurrenceIsResolved(
                        medicationId: medication.id, start: occurrence.at, slots: resolvedSlots,
                        deviceTimeZone: calendar.timeZone, accountTimeZone: calendar.timeZone
                    )
                    && !doses.contains(where: { $0.medicationId == medication.id && isSameSlot($0.scheduledFireDate, occurrence.at) })
                {
                    doses.append(DoseActivity(
                        medicationId: medication.id,
                        medicationName: medication.name,
                        doseText: medication.shownDose,
                        scheduledFireDate: occurrence.at
                    ))
                }
            }
        }
        // Stable for one minute: the medication earlier in the list goes
        // first, as in `doseToSurface`.
        return doses.enumerated()
            .sorted { ($0.element.scheduledFireDate, $0.offset) < ($1.element.scheduledFireDate, $1.offset) }
            .map(\.element)
    }

    /// The plan for the surfaced dose: the first open dose after it. A second
    /// medication of the same minute gets none of its own, as before; the
    /// surfaced one hands over once it is taken.
    static func ahead(open: [DoseActivity], surfaced: DoseActivity?, mayPlan: Bool = true) -> Ahead {
        let next = open.first { dose in
            guard let surfaced else { return true }
            return dose.scheduledFireDate.timeIntervalSince(surfaced.scheduledFireDate) > slotTolerance
        }
        return Ahead(next: next, surfaced: surfaced, open: open, mayPlan: mayPlan)
    }

    private static let slotTolerance: TimeInterval = 60

    private static func isSameSlot(_ lhs: Date, _ rhs: Date) -> Bool {
        abs(lhs.timeIntervalSince(rhs)) < 1
    }
}

// MARK: - What happens to the planned Activities

extension MedicationLiveActivityPlan {
    /// One dose as an Activity shows it. The texts are fixed for the life of
    /// an Activity, so a planned one with another dose or name is wrong.
    struct Shown: Equatable {
        let medicationId: String
        let slot: Date
        let name: String
        let dose: String

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.medicationId == rhs.medicationId && isSameSlot(lhs.slot, rhs.slot)
                && lhs.name == rhs.name && lhs.dose == rhs.dose
        }
    }

    /// One Activity iOS holds back until its start date.
    struct Planned: Equatable {
        let id: String
        let shown: Shown
    }

    /// What to do with the planned Activities: end these, request one, and
    /// end the replaced ones once iOS took the request.
    struct AheadDecision: Equatable {
        var end: [String] = []
        var requests = false
        var replaced: [String] = []
    }

    /// - A planned Activity of the next dose stays; a second one of it goes.
    /// - One of the surfaced dose stays while no Activity of that dose runs: a
    ///   background wake cannot start one, and the planned one still comes. As
    ///   soon as one runs it goes, so the dose never stands there twice.
    /// - A pass that may only remove keeps what is still open.
    /// - A planned dose that is still open but no longer the next one is
    ///   ``AheadDecision/replaced``: a background pass may not request, and it
    ///   must not leave the phone with no planned dose at all.
    /// - Everything else goes: the dose was taken, moved, changed or belongs to
    ///   an account that signed out.
    static func aheadDecision(
        planned: [Planned],
        next: Shown?,
        surfaced: Shown?,
        surfacedRuns: Bool,
        open: [Shown],
        mayPlan: Bool
    ) -> AheadDecision {
        var decision = AheadDecision()
        var kept: [Shown] = []
        var stillOpen: [String] = []
        for entry in planned {
            let wanted = if mayPlan {
                entry.shown == next || (entry.shown == surfaced && !surfacedRuns)
            } else {
                open.contains(entry.shown) || (entry.shown == surfaced && !surfacedRuns)
            }
            if wanted, !kept.contains(entry.shown) {
                kept.append(entry.shown)
            } else if mayPlan, !wanted, entry.shown != surfaced, open.contains(entry.shown) {
                stillOpen.append(entry.id)
            } else {
                decision.end.append(entry.id)
            }
        }
        if mayPlan, let next { decision.requests = !kept.contains(next) }
        if decision.requests {
            decision.replaced = stillOpen
        } else {
            decision.end += stillOpen
        }
        return decision
    }
}
