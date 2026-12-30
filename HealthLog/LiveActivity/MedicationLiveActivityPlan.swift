import Foundation

/// **Pure Live-Activity lifecycle decisions.**
///
/// The `ActivityKit`-touching controller (``MedicationLiveActivityController``)
/// is hard to unit-test because `Activity.request` needs a live OS surface.
/// This enum holds the **pure** decisions that drive it — given the
/// medications + today's intakes + a clock, which dose (if any) deserves a
/// Live Activity right now, and what status/end-action a given intake maps
/// to. Unit tests cover this directly; the controller is a thin imperative
/// shell over these decisions.
///
/// Deliberately `Foundation`-only and free of `ActivityKit` so it compiles
/// in plain `swift test` and in the app target identically.
enum MedicationLiveActivityPlan {
    /// A concrete instruction to surface a Live Activity for one dose.
    struct DoseActivity: Equatable {
        let medicationId: String
        let medicationName: String
        let doseText: String
        let scheduledFireDate: Date
        /// The server-gated overdue verdict for this dose, computed
        /// in the app process via ``isOverdue(medication:now:calendar:)`` so the
        /// widget extension (which cannot call the server) renders danger styling
        /// from the SAME truth the in-app card uses, not its own
        /// `Date.now > countdownTarget`. Defaults `false` for back-compat callers.
        var isOverdue: Bool = false
        /// Until when the dose counts as open (`graceUntil` of its slot).
        /// After it the plan names the next one.
        var openUntil: Date?
    }

    /// Window (seconds) **before** the scheduled fire time at which the
    /// Live Activity should appear. A dose due in > this many seconds is
    /// not yet surfaced (avoids an all-day countdown for a 22:00 dose at
    /// 07:00). Default: 2 h — long enough that the banner is genuinely a
    /// "coming up" affordance, short enough not to clutter the Lock Screen.
    static let leadWindow: TimeInterval = 2 * 60 * 60

    /// How long **after** the scheduled time a still-untaken dose keeps its
    /// Live Activity before it is considered expired and ended. Default
    /// 3 h mirrors the missed-dose grace the reminder pipeline uses.
    static let overdueGrace: TimeInterval = 3 * 60 * 60

    /// **One zone for the card and the Lock Screen.** The calendar the
    /// plan reads its occurrences, its "resolved" minute and its overdue
    /// verdict in: the account zone the server keeps (`/me`), which is the
    /// zone `MedicationCard` grades the same dose window in. The device zone
    /// only stands in until the account zone is known.
    static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// Pick the single dose (if any) that should currently own a Live
    /// Activity: the soonest dose whose scheduled fire time falls inside
    /// `[now - overdueGrace, now + leadWindow]`, that is not already
    /// taken/skipped in today's intakes, whose medication has notifications
    /// enabled + is active, **and** whose per-medication Live-Activity
    /// toggle is on.
    ///
    /// **Per-medication gate:** `isLiveActivityEnabled` is a
    /// pure predicate keyed by medication id (backed by
    /// `DeliveryPreferencesStore.enabledPredicate(for: .liveActivity)`, default
    /// OFF). Only medications the user
    /// explicitly opted in surface a Live Activity — time-critical meds
    /// yes, the long tail no. Defaults to "all enabled" so existing callers
    /// / tests that don't pass it keep their prior behaviour; the live
    /// reconcile path always passes the real preference snapshot.
    ///
    /// Returns `nil` when nothing qualifies — the caller ends any running
    /// Activity in that case.
    static func doseToSurface(
        medications: [Medication],
        intakes: [MedicationIntake],
        now: Date,
        calendar: Calendar = .current,
        isLiveActivityEnabled: (String) -> Bool = { _ in true },
        serverDoseState: Bool = MedicationServerResolvedSlots.isAvailable()
    ) -> DoseActivity? {
        var best: (date: Date, activity: DoseActivity)?
        for medication in medications
            where medication.countsAsActive
            && medication.notificationsEnabled
            // v1.39.1 — nothing is ever due on a medication kept as a
            // record; v1.39.4 — nor offered on one the server calls not
            // actionable today.
            && medication.offersIntakeActions
            && isLiveActivityEnabled(medication.id)
        {
            guard let occurrence = openOccurrence(
                medication: medication,
                intakes: intakes,
                now: now,
                calendar: calendar
            ) else { continue }
            let fire = occurrence.at

            let activity = DoseActivity(
                medicationId: medication.id,
                medicationName: medication.name,
                doseText: medication.shownDose,
                scheduledFireDate: fire,
                // #191: the server's verdict for this slot when it sent one,
                // the local window grading otherwise.
                isOverdue: MedicationServerResolvedSlots.serverOverdue(
                    medicationId: medication.id,
                    slot: fire,
                    intakes: intakes,
                    now: now,
                    enabled: serverDoseState
                ) ?? isOverdue(medication: medication, now: now, calendar: calendar),
                openUntil: occurrence.graceUntil
            )
            if let current = best {
                if fire < current.date { best = (fire, activity) }
            } else {
                best = (fire, activity)
            }
        }
        return best?.activity
    }

    /// **The nearest occurrence to surface for a medication,
    /// across every `ScheduleEntry`, via `MedicationRecurrenceEngine`.**
    ///
    /// Replaces the prior day-walk: for each entry we ask the engine for the
    /// next occurrence after `now - leadWindow` so a currently-overdue dose
    /// (still inside its per-schedule grace) is surfaced, and pick the one
    /// closest to `now`. Rolling surfaces its single overdue/next slot;
    /// one-shot surfaces once. Returns `nil` when nothing is schedulable.
    static func nextOrCurrentOccurrence(
        medication: Medication,
        now: Date,
        calendar: Calendar = .current
    ) -> MedicationRecurrenceEngine.Occurrence? {
        let context = MedicationRecurrenceEngine.Context(
            medication: medication,
            timeZone: calendar.timeZone,
            now: now
        )
        // Look back far enough that a just-overdue dose (up to a day) is still
        // returned; the per-occurrence grace gate in `doseToSurface` then
        // decides whether it is still worth showing.
        let lookback = now.addingTimeInterval(-overdueGrace - leadWindow)
        var best: MedicationRecurrenceEngine.Occurrence?
        for entry in medication.schedule.entries {
            guard let occurrence = MedicationRecurrenceEngine.nextOccurrence(
                after: lookback,
                entry: entry,
                context: context
            ) else { continue }
            if let current = best {
                if closer(to: now, between: current.at, and: occurrence.at) == occurrence.at {
                    best = occurrence
                }
            } else {
                best = occurrence
            }
        }
        return best
    }

    /// **bughunt #12 — the dose to surface, across every slot of an entry.**
    /// An entry with 08:00 and 09:00 answered only its 08:00 dose: once
    /// that was taken, skipped or past its grace, the 09:00 dose never got
    /// an Activity. Each entry now walks its occurrences from the lookback
    /// to the lead window and offers the earliest one that is inside its
    /// own `graceUntil` (driven by the schedule's `reminderGraceMinutes`),
    /// can still be taken (``takeableUntil(_:entry:medication:intakes:context:calendar:)``),
    /// owed, and not yet taken or skipped; across entries the one nearest
    /// to `now` wins, as in ``nextOrCurrentOccurrence(medication:now:calendar:)``.
    static func openOccurrence(
        medication: Medication,
        intakes: [MedicationIntake],
        now: Date,
        calendar: Calendar = .current
    ) -> MedicationRecurrenceEngine.Occurrence? {
        let context = MedicationRecurrenceEngine.Context(
            medication: medication,
            timeZone: calendar.timeZone,
            now: now
        )
        let horizon = now.addingTimeInterval(leadWindow)
        var best: MedicationRecurrenceEngine.Occurrence?
        for entry in medication.schedule.entries {
            var after = now.addingTimeInterval(-overdueGrace - leadWindow)
            while let occurrence = MedicationRecurrenceEngine.nextOccurrence(after: after, entry: entry, context: context),
                  occurrence.at <= horizon
            {
                after = occurrence.at
                // #191 (final): a dose already past when the medication was
                // created is not owed; no countdown for it.
                let resolved = isResolved(
                    medicationId: medication.id, scheduledFor: occurrence.at, intakes: intakes, calendar: calendar
                )
                guard now <= occurrence.graceUntil, isOwed(fire: occurrence.at, medication: medication), !resolved,
                      now <= takeableUntil(
                          occurrence, entry: entry, medication: medication, intakes: intakes, context: context, calendar: calendar
                      ) else { continue }
                if let current = best {
                    if closer(to: now, between: current.at, and: occurrence.at) == occurrence.at {
                        best = occurrence
                    }
                } else {
                    best = occurrence
                }
                break
            }
        }
        return best
    }

    /// **Deprecated shim** — the legacy day-walk fire-date resolver, kept for
    /// any caller still on the flat schedule surface. Prefer
    /// ``nextOrCurrentOccurrence(medication:now:calendar:)``.
    static func nextOrCurrentFireDate(
        schedule: MedicationSchedule,
        now: Date,
        calendar: Calendar = .current
    ) -> Date? {
        guard !schedule.times.isEmpty else { return nil }
        let sortedTimes = schedule.times.sorted()
        var candidate: Date?
        for offset in -1 ... 14 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else {
                continue
            }
            guard schedule.fires(on: day, calendar: calendar) else { continue }
            for time in sortedTimes {
                guard let instant = calendar.date(
                    bySettingHour: time.hour,
                    minute: time.minute,
                    second: 0,
                    of: day
                ) else { continue }
                if instant < now.addingTimeInterval(-overdueGrace) { continue }
                candidate = closer(to: now, between: candidate, and: instant)
            }
        }
        return candidate
    }

    /// Prefer a currently-due/overdue instant over a far-future one: pick
    /// the instant whose absolute distance to `now` is smallest (so a
    /// dose due 1 h ago beats one due 23 h from now). On an exact tie —
    /// e.g. a 07:00 and a 09:00 dose viewed at 08:00 — the **upcoming**
    /// instant wins, because a not-yet-due dose is the more useful thing to
    /// surface than a just-missed one.
    private static func closer(to now: Date, between current: Date?, and next: Date) -> Date {
        guard let current else { return next }
        let curDist = abs(current.timeIntervalSince(now))
        let nextDist = abs(next.timeIntervalSince(now))
        if curDist == nextDist {
            // Tie → prefer the future (upcoming) instant.
            return next.timeIntervalSince(now) >= 0 ? next : current
        }
        return curDist <= nextDist ? current : next
    }

    /// Whether today's intakes already record a taken/skipped/snoozed
    /// resolution for `(medicationId, scheduledFor)`. Matching is by
    /// medication id + same calendar minute so a server `scheduledAt`
    /// that differs by seconds still matches.
    static func isResolved(
        medicationId: String,
        scheduledFor: Date,
        intakes: [MedicationIntake],
        calendar: Calendar = .current
    ) -> Bool {
        intakes.contains { intake in
            guard intake.medicationId == medicationId else { return false }
            guard intake.status == .taken || intake.status == .skipped else { return false }
            // #191: a row bound to its slot by the server matches on that slot.
            return calendar.isDate(
                intake.doseState?.slotInstant ?? intake.scheduledAt,
                equalTo: scheduledFor,
                toGranularity: .minute
            )
        }
    }

    /// The server-gated overdue verdict the
    /// Live Activity must carry into the widget extension.
    ///
    /// Starts with the server-authoritative `nextDueOverdue` fallback for
    /// cadences the local grid cannot see. Otherwise the local current-window
    /// reducer supplies the severity while honouring a strictly-future server
    /// due, so rolling/weekly off-days stay neutral.
    ///
    /// Only `.late` / `.veryLate` are danger affordances. `.inWindow` means
    /// the dose is actionable but still on time, so the widget must keep its
    /// neutral countdown styling — never derive danger from the bare
    /// `Date.now > countdownTarget` value that bypassed the server gate.
    /// #191 (final) — a slot before the medication's creation is not owed;
    /// a rolling cadence is exempt.
    static func isOwed(fire: Date, medication: Medication) -> Bool {
        guard let createdAt = medication.createdAt else { return true }
        let rolling = medication.schedule.entries.contains {
            if case .rolling = $0.cadence { return true }
            return false
        }
        return rolling || fire >= createdAt
    }

    static func isOverdue(
        medication: Medication,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        if MedicationWindowStatus.serverOverdueFallback(
            medication: medication,
            now: now
        ) != nil {
            return true
        }
        let status = MedicationWindowStatus.reduce(
            medication: medication,
            now: now,
            timeZone: calendar.timeZone
        )
        switch status {
        case .late, .veryLate:
            return true
        case .inWindow, nil:
            return false
        }
    }
}

// MARK: - How long a dose can be taken

extension MedicationLiveActivityPlan {
    /// **The last moment a take of this dose still counts.** After it the
    /// server calls the dose missed.
    ///
    /// The server's own instant when today's row carries it. Else its default
    /// (`dose-window-defaults.ts`): four hours, four days for a dose that comes
    /// weekly or less often, and never into the time of the medication's next
    /// dose. A grace the person set for the reminder is kept if it is longer.
    ///
    /// The reminder's grace alone is no such end. It is too short for a dose
    /// that is overdue but still to be taken, and for a medication set up on
    /// the web with several times a day it spans the whole day: at 20:00 it
    /// still held the 13:00 dose open.
    static func takeableUntil(
        _ occurrence: MedicationRecurrenceEngine.Occurrence,
        entry: ScheduleEntry,
        medication: Medication,
        intakes: [MedicationIntake],
        context: MedicationRecurrenceEngine.Context,
        calendar: Calendar
    ) -> Date {
        let end = missedAfter(occurrence, entry: entry, medication: medication, intakes: intakes, context: context, calendar: calendar)
        let chosen = entry.reminderGraceMinutes.map { min(occurrence.at.addingTimeInterval(TimeInterval($0) * 60), end.limit) }
        return max(end.at, chosen ?? .distantPast)
    }

    /// **When the dose of `row` counts as missed**, for the choice of the dose
    /// a tap or the form means: the server's instant, else its default. A
    /// longer grace set for the reminder keeps the dose on show, but does not
    /// make a take mean it: with 07:00 and 23:00 and eight hours of grace, a
    /// tap at five in the morning is for seven, here as on the server. Four
    /// hours for a dose no schedule entry has.
    static func missedAfter(_ row: MedicationIntake, medication: Medication, now: Date, timeZone: TimeZone) -> Date {
        let slot = row.doseState?.slotInstant ?? row.scheduledAt
        if let named = row.doseState?.missedAfter { return named }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now)
        return medication.schedule.entries.compactMap { entry -> Date? in
            guard let occurrence = MedicationRecurrenceEngine.nextOccurrence(
                after: slot.addingTimeInterval(-60), entry: entry, context: context
            ), calendar.isDate(slot, equalTo: occurrence.at, toGranularity: .minute) else { return nil }
            return missedAfter(
                occurrence, entry: entry, medication: medication, intakes: [], context: context, calendar: calendar
            ).at
        }.max() ?? slot.addingTimeInterval(4 * 60 * 60)
    }

    /// The end of the dose without the person's own grace, and the time before
    /// the next dose that no grace passes.
    private static func missedAfter(
        _ occurrence: MedicationRecurrenceEngine.Occurrence,
        entry: ScheduleEntry,
        medication: Medication,
        intakes: [MedicationIntake],
        context: MedicationRecurrenceEngine.Context,
        calendar: Calendar
    ) -> (at: Date, limit: Date) {
        let hour: TimeInterval = 60 * 60
        let at = occurrence.at
        let isSparse = isSparse(entry.cadence)
        let onTimeEnd = at.addingTimeInterval(onTimeSpan(occurrence.timeOfDay, entry: entry))
        // One more than five days on limits nothing.
        let ahead = at.addingTimeInterval(60) ... at.addingTimeInterval(5 * 24 * hour)
        let next = medication.schedule.entries.compactMap {
            MedicationRecurrenceEngine.occurrences(in: ahead, entry: $0, context: context.withoutServerNextDue).first?.at
        }.min()
        let limit = next.map { next in
            let beforeNext = next.addingTimeInterval(-hour)
            guard isSparse else { return max(beforeNext, onTimeEnd) }
            return max(next.addingTimeInterval(-24 * hour), min(beforeNext, at.addingTimeInterval(4 * hour)))
        } ?? .distantFuture
        let usual = isSparse ? at.addingTimeInterval(4 * 24 * hour) : onTimeEnd.addingTimeInterval(3 * hour)
        let named = intakes.first {
            $0.medicationId == medication.id && $0.doseState?.missedAfter != nil
                && calendar.isDate($0.doseState?.slotInstant ?? $0.scheduledAt, equalTo: at, toGranularity: .minute)
        }?.doseState?.missedAfter
        return (named ?? min(usual, limit), limit)
    }

    /// Whether the server grants a dose of this cadence days instead of hours
    /// (`doseCadenceFamily`).
    private static func isSparse(_ cadence: Cadence) -> Bool {
        switch cadence {
        case .weekdays, .everyNWeeks, .monthly, .everyNMonths, .yearly: true
        case let .rolling(days): days >= 2
        case .daily, .legacy, .cyclic, .oneShot, .asNeeded: false
        }
    }

    /// From the dose's time to the end of its on-time window: the one set for
    /// it, else an hour.
    private static func onTimeSpan(_ time: TimeOfDay, entry: ScheduleEntry) -> TimeInterval {
        let key = String(format: "%02d:%02d", time.hour, time.minute)
        guard let window = entry.doseWindows?.first(where: { $0.timeOfDay == key }),
              let start = TimeOfDay.parse(window.start), let end = TimeOfDay.parse(window.end) else { return 60 * 60 }
        let past = (end.hour - time.hour) * 60 + end.minute - time.minute
        // A window that ends before it starts runs past midnight.
        let runsOver = end.hour * 60 + end.minute < start.hour * 60 + start.minute
        return TimeInterval(max(0, runsOver ? past + 24 * 60 : past) * 60)
    }
}

// MARK: - Slot binding of a running Activity

extension MedicationLiveActivityPlan {
    /// One running Activity of a medication, reduced to what the slot decision
    /// reads. `slot` is the attribute the "Taken" button books against.
    struct RunningSlot: Equatable {
        let id: String
        let slot: Date
        let isLive: Bool
    }

    /// What `start` does with the medication's running Activities.
    enum SlotDecision: Equatable {
        /// An Activity for exactly this slot runs: update it, end the others.
        case reuse(id: String, end: [String])
        /// None runs for this slot: end the live ones, request a new one.
        case request(end: [String])
    }

    /// The attributes of an Activity are fixed for its lifetime, so a new slot
    /// can never be written into a running one. Reusing it would show the old
    /// "due at" and book the old slot. Ended Activities are left alone.
    static func slotDecision(running: [RunningSlot], requestedSlot: Date) -> SlotDecision {
        let live = running.filter(\.isLive)
        if let match = live.first(where: { abs($0.slot.timeIntervalSince(requestedSlot)) < 1 }) {
            return .reuse(id: match.id, end: live.filter { $0.id != match.id }.map(\.id))
        }
        return .request(end: live.map(\.id))
    }
}
