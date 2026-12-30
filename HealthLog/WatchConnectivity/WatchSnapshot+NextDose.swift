import Foundation

// MARK: - H2: trust in a due dose

public extension WatchSnapshot {
    /// How long before its time a dose state may be from and still be trusted
    /// once the dose is due. The phone widget's rule
    /// (`WidgetTimelinePolicy.dueSnapshotMaxLead`), kept in step by a test.
    static let dueDoseMaxLead: TimeInterval = 2 * 60 * 60

    /// **H2** — `true` when `dose` is due at `now` but the dose state is from
    /// more than ``dueDoseMaxLead`` before its time: it may have been taken
    /// elsewhere since. The wrist shows it neutrally with "As of", and the
    /// complication does not name it as the next dose. A snapshot without
    /// ``dosesAsOf`` (an older phone build) trusts its doses as before.
    ///
    /// A dose of the day before has its own ``Dose/asOf``: today's list says
    /// nothing about it. It is trusted only when it was open at its time or
    /// later, because nothing else will correct it.
    func isDoseStateUntrusted(for dose: Dose, now: Date = Date()) -> Bool {
        guard dose.isActionable, now >= dose.scheduledAt else { return false }
        if let asOf = dose.asOf { return asOf < dose.scheduledAt }
        guard let dosesAsOf else { return false }
        return dose.scheduledAt.timeIntervalSince(dosesAsOf) > Self.dueDoseMaxLead
    }

    /// `true` while a dose is due whose state is not trusted. It is left out
    /// of ``nextOpenDose(now:)``, so "nothing open" then does not mean "all
    /// done": the complication has to say that it does not know.
    func hasUntrustedDueDose(now: Date = Date(), in day: [Dose]? = nil) -> Bool {
        (day ?? doses).contains { isDoseStateUntrusted(for: $0, now: now) }
    }
}

// MARK: - Which dose is next (#364)

public extension WatchSnapshot.Dose {
    /// How far ahead the phone widget names a dose
    /// (`MedicationLiveActivityPlan.leadWindow`), kept in step by a test.
    static let surfaceLead: TimeInterval = 2 * 60 * 60

    /// How long a dose stays the next one when the phone sent no
    /// ``openUntil`` (`MedicationLiveActivityPlan.overdueGrace`).
    static let defaultGrace: TimeInterval = 3 * 60 * 60

    /// The last moment the phone widget names this dose.
    var surfaceDeadline: Date {
        openUntil ?? scheduledAt.addingTimeInterval(Self.defaultGrace)
    }

    /// The last moment the wrist names this dose as next. A snoozed dose gets
    /// its grace again, counted from the time it was moved to.
    var nameableUntil: Date {
        guard let snoozedUntil else { return surfaceDeadline }
        return max(surfaceDeadline, snoozedUntil.addingTimeInterval(surfaceDeadline.timeIntervalSince(scheduledAt)))
    }

    /// The last moment this dose is due: its grace, but never past the moment
    /// it can still be taken. A medication set up on the web with several
    /// times a day has a grace that spans the day.
    var dueDeadline: Date {
        takeableUntil.map { min($0, surfaceDeadline) } ?? surfaceDeadline
    }

    /// ``dueDeadline``, counted again from the time a snooze moved it to.
    var nextDeadline: Date {
        guard let snoozedUntil else { return dueDeadline }
        return max(dueDeadline, snoozedUntil.addingTimeInterval(dueDeadline.timeIntervalSince(scheduledAt)))
    }

    /// Nobody took it in its time, but a take still counts.
    func isOverdue(at now: Date) -> Bool {
        guard let takeableUntil else { return false }
        return now > dueDeadline && now <= takeableUntil
    }
}

public extension WatchSnapshot {
    /// What the dose complication says at one moment.
    enum DoseGlance: Sendable, Equatable {
        /// This dose is next.
        case dose(Dose)
        /// The snapshot is too old, a due dose may have been taken elsewhere,
        /// or the phone never answered a tap.
        case unknown
        /// Nothing is next, but an earlier dose was neither taken nor skipped.
        case stillOpen
        /// Nothing is left to do here, but the phone has not answered yet.
        case sending
        /// Every dose of the day is taken or skipped.
        case allDone
        /// The iPhone's list of the day is here and has no dose on it.
        case nothingPlanned
    }

    /// The dose the wrist may name as next at `now`, by the phone widget's
    /// rule: the dose the phone names itself while it is still in its time,
    /// then the soonest one inside its window, then the latest overdue one
    /// that can still be taken. Outside of all that, where the phone widget
    /// names none, the soonest dose still to come.
    ///
    /// A dose past its time never hides a later one: at 20:00 the 08:00 dose
    /// nobody confirmed is no longer "next". It stays in the watch app's list.
    func nextOpenDose(now: Date = Date(), in day: [Dose]? = nil) -> Dose? {
        let open = (day ?? doses).filter { $0.isActionable && !isDoseStateUntrusted(for: $0, now: now) }
        let inTime = open.filter { now <= $0.nextDeadline }
        if let named = inTime.first(where: { $0.id == nextDoseID }), now <= named.dueDeadline { return named }
        let surfaced = inTime.first {
            $0.isReminded != false
                && now >= $0.scheduledAt.addingTimeInterval(-Dose.surfaceLead)
                && now <= $0.dueDeadline
        }
        if let surfaced { return surfaced }
        let overdue = open.filter { $0.isReminded != false && $0.isOverdue(at: now) }
        let last = overdue.map(\.scheduledAt).max()
        return overdue.first { $0.scheduledAt == last } ?? inTime.first
    }

    /// `day` and, beside a dose of it that is still open, those due shortly
    /// after midnight: at 23:50 the dose of 00:00 is next, not the 12:00 one
    /// nobody took. The phone's rule (`MedicationTapDose`).
    func nameableDoses(among day: [Dose], now: Date, calendar: Calendar = .person) -> [Dose] {
        guard day.contains(where: \.isActionable) else { return day }
        return day + (extras?.upcomingDoses ?? []).filter { dose in
            dose.isActionable && dose.scheduledAt > now && dose.scheduledAt.timeIntervalSince(now) <= Dose.takeLead
                && !calendar.isDate(dose.scheduledAt, inSameDayAs: now) && !day.contains { $0.id == dose.id }
        }
    }

    /// The one decision every family of the dose complication draws.
    /// `tracker` holds what was tapped on the wrist since: such a dose is no
    /// longer next, and "All done" waits for the phone's answer (F8).
    func doseGlance(
        now: Date = Date(), calendar: Calendar = .person, tracker: WatchDoseTracker = WatchDoseTracker()
    ) -> DoseGlance {
        // M10: the day rule as well as the 16 h cut-off. A due dose of
        // unknown state counts too: without it the face said "All done" at
        // the very time the dose was due.
        guard now.timeIntervalSince(generatedAt) <= Self.nextDoseMaxAge, let known = doses(on: now, calendar: calendar) else {
            return .unknown
        }
        let day = tracker.applied(to: known)
        if hasUntrustedDueDose(now: now, in: day) { return .unknown }
        let near = tracker.applied(to: nameableDoses(among: known, now: now, calendar: calendar))
        if let dose = nextOpenDose(now: now, in: near) { return .dose(dose) }
        if day.contains(where: \.isActionable) { return .stillOpen }
        if tracker.isUnsure(known, now: now) { return .unknown }
        if tracker.isSending(known, now: now) { return .sending }
        // Nor while a tap of an earlier day is not known to be saved (#386).
        if !tracker.unanswered(besides: known).isEmpty || !tracker.notSaved(besides: known).isEmpty {
            return .unknown
        }
        // The doses sent ahead for the new day may not be all of them: a
        // course can begin today. Only the phone's list of the day is.
        if isStaleForToday(now: now, calendar: calendar) { return .unknown }
        guard !known.contains(where: { $0.isFromDayBefore != true }) else { return .allDone }
        // Counted, but not listed: only the count can say that all is done.
        if scheduledCount > 0 { return takenCount >= scheduledCount ? .allDone : .unknown }
        // An empty list says so only once the iPhone has read it. Sent before
        // that, it looks the same and means nothing.
        return dosesAsOf == nil ? .unknown : .nothingPlanned
    }

    /// The moments after `now` at which ``nextOpenDose(now:in:)`` can name
    /// another dose: a window opens, a dose comes due, its time is over. And
    /// from when it can be taken on the face.
    /// A dose is named up to and including its last moment, so the change
    /// is one second later. The next day's doses count too.
    func nextDoseBoundaries(after now: Date = Date()) -> [Date] {
        let known = doses + (extras?.upcomingDoses ?? [])
        let dates = known.filter(\.isActionable).flatMap { dose in
            [
                dose.scheduledAt.addingTimeInterval(-Dose.surfaceLead),
                dose.scheduledAt.addingTimeInterval(-Dose.takeLead),
                dose.scheduledAt,
                dose.surfaceDeadline.addingTimeInterval(1),
                dose.nameableUntil.addingTimeInterval(1),
                dose.dueDeadline.addingTimeInterval(1),
                dose.nextDeadline.addingTimeInterval(1),
                dose.takeableUntil?.addingTimeInterval(1)
            ].compactMap(\.self)
        }
        return Array(Set(dates.filter { $0 > now })).sorted()
    }
}
