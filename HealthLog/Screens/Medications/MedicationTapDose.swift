import Foundation

/// **Which dose "Taken" means when nobody names a time.**
///
/// 1. The latest open dose whose time has come, however late it is: an earlier
///    open dose always wins (the server's `nearest-open-slot.ts`). Of last
///    evening's only one that can still be taken: at 00:10 the one of 23:30,
///    not tonight's.
/// 2. A coming one goes before it only when it is due itself, at most an hour
///    ahead (``DoseTakeRule/dueLead``), and nearer: with 08:00 forgotten, 12:00
///    is meant at 11:30 and not at 10:30. Midnight changes nothing: at 23:50
///    the dose of 00:00 goes before the 12:00 one nobody took.
/// 3. With none due, the next one up to six hours ahead. One further ahead is
///    never taken by such a tap; the surface asks. Late in the evening the
///    next one may be tomorrow's (``comingAfterToday(_:doses:settled:timeZone:now:)``).
///
/// 4. Within a quarter of an hour of the last take a coming dose more than an
///    hour ahead is asked about too: it is likely the same tap once more
///    (``DoseTakeRule/isSecondTap(for:lastTakenAt:now:)``).
///
/// Every surface says before the tap which dose it is about
/// (``words(for:now:calendar:)``).
enum MedicationTapDose: Equatable {
    /// The tap records this dose.
    case dose(MedicationIntake)
    /// The only open dose is hours ahead, or the last one was taken just now:
    /// show the form, record nothing.
    case ask(MedicationIntake)
    /// No open dose is known.
    case none

    /// How far ahead a dose may lie to be meant, the reach of the intake form.
    nonisolated static let reach = IntakeSlotAttribution.nearSlotCeilingMinutes * 60

    /// The dose a tap records; `nil` where it asks or knows none.
    var recorded: MedicationIntake? {
        if case let .dose(row) = self { row } else { nil }
    }

    /// The dose the surface names: the recorded one, or the one it asks about.
    var named: MedicationIntake? {
        switch self {
        case let .dose(row), let .ask(row): row
        case .none: nil
        }
    }

    /// `rows`: today's, the day before's that can still be taken
    /// (``MedicationsStore/openDosesOverMidnight(now:)``) and the first one
    /// after today (``comingAfterToday(_:doses:settled:timeZone:now:)``), all in
    /// one choice.
    nonisolated static func resolve(
        medicationId: String, rows: [MedicationIntake], lastTakenAt: Date? = nil, now: Date
    ) -> MedicationTapDose {
        let open = rows.filter {
            $0.medicationId == medicationId && ($0.status == .pending || $0.status == .snoozed)
                && ($0.doseState.flatMap { MedicationDosePhase(wire: $0.state) }?.isOpen ?? true)
        }.sorted { $0.slotAt < $1.slotAt }
        let due = open.last { $0.slotAt <= now }
        let coming = open.first { $0.slotAt > now }
        if let due {
            // The coming one only when it is due itself, and nearer.
            guard let coming, coming.slotAt.timeIntervalSince(now) <= DoseTakeRule.dueLead,
                  coming.slotAt.timeIntervalSince(now) < now.timeIntervalSince(due.slotAt) else { return .dose(due) }
            return .dose(coming)
        }
        guard let coming else { return .none }
        let isMeant = isInReach(coming.slotAt, now: now)
            && !DoseTakeRule.isSecondTap(for: coming.slotAt, lastTakenAt: lastTakenAt, now: now)
        return isMeant ? .dose(coming) : .ask(coming)
    }

    /// The first dose of the coming days by ``MedicationNextDose``, under the id
    /// that names its slot. Up to six hours ahead a tap may mean it. Further
    /// ahead it is asked about once a dose of today is done; on a day without a
    /// dose none is named.
    nonisolated static func comingAfterToday(
        _ medication: Medication, doses: [MedicationIntake], settled: [MedicationSettledDose], timeZone: TimeZone, now: Date
    ) -> MedicationIntake? {
        let calendar = MedicationDueRule.calendar(timeZone: timeZone)
        guard medication.countsAsActive, medication.offersIntakeActions, !medication.asNeeded,
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
              let next = MedicationNextDose.first(from: tomorrow, medication: medication, settled: settled, timeZone: timeZone) else { return nil }
        let isDoneToday = doses.contains {
            $0.medicationId == medication.id && ($0.status == .taken || $0.status == .skipped)
                && calendar.isDate($0.slotAt, inSameDayAs: now)
        }
        guard isInReach(next, now: now) || isDoneToday else { return nil }
        return MedicationIntake(
            id: MedicationIntake.synthesizedPlaceholderID(medicationId: medication.id, scheduledAt: next),
            medicationId: medication.id, scheduledAt: next, status: .pending
        )
    }

    /// Whether a slot ahead is near enough to be meant without asking.
    nonisolated static func isInReach(_ slot: Date, now: Date) -> Bool {
        slot.timeIntervalSince(now) <= reach
    }

    /// Whether a tap on `dose` opens the form instead of recording it: taken
    /// or skipped, it lies beyond ``reach``, or the last one was taken just now.
    /// A reminder can be put off at any time.
    nonisolated static func asks(
        about dose: MedicationIntake, _ status: IntakeStatus, lastTakenAt: Date? = nil, now: Date
    ) -> Bool {
        status != .snoozed && (!isInReach(dose.slotAt, now: now)
            || DoseTakeRule.isSecondTap(for: dose.slotAt, lastTakenAt: lastTakenAt, now: now))
    }

    /// "For the 23:30 dose", with the day when it is not today's.
    nonisolated static func words(for slot: Date, now: Date, calendar: Calendar = .person) -> String {
        let time = HLTimeFormat.time(slot)
        if calendar.isDate(slot, inSameDayAs: now) {
            return String(format: String(localized: "med.ledger.for_dose", defaultValue: "For the %@ dose"), time)
        }
        return String(
            format: String(localized: "glp1.site.offer.detail", defaultValue: "For the dose on %@"),
            "\(HLDateFormat.dayMonth(slot)), \(time)"
        )
    }
}
