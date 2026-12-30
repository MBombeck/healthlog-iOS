import Foundation

/// **What "To do today" says about the medications** (Alex, 28 Nov 2026):
/// the next dose by name, not a count. "Lisinopril um 08:00", past its on-time
/// window "Lisinopril überfällig seit 08:00", with everything taken "Alles
/// eingenommen". The number of doses still open stands only as a short
/// addition, and only while more than one is open ("…, noch 3 heute").
///
/// Built from the dose state the server resolved, never from the device's
/// clock against a schedule: per medication the resolved dose
/// (`complianceDisplay.currentDose`, moved along its own instants as the
/// medication page does), else the medication's own slot (`nextDueAt` with
/// `nextDueOverdue`, overdue in the sense of server #1641). How many doses are
/// open today comes from today's rows as the server delivered them.
enum TodayMedicationLine: Equatable {
    /// The next open dose, by name and time.
    case due(name: String, at: Date, openToday: Int)
    /// A dose past its on-time window that can still be taken.
    case overdue(name: String, since: Date, openToday: Int)
    /// Every dose of today is taken or skipped.
    case allTaken
    /// Nothing scheduled today, or nothing known yet: the server's own words stand.
    case none

    /// A dose is named although today has none open.
    var isFromLastEvening: Bool {
        switch self {
        case let .due(_, _, open), let .overdue(_, _, open): open == 0
        case .allTaken, .none: false
        }
    }

    /// One medication as the line reads it.
    struct Candidate: Equatable {
        let name: String
        let currentDose: ComplianceCurrentDose?
        let nextDueAt: Date?
        let nextDueOverdue: Bool
        /// The medication, so the line's dose can be taken from Home.
        var medicationId: String?
        /// The dose "Taken" records (``MedicationTapDose``). The line names
        /// this one and no other.
        var tapSlot: Date?
        var tapIsOverdue = false
    }

    /// Pure: the line for `candidates` (the medications with a dose open
    /// today, or last evening's still to take: then nothing is "all taken") and today's count. An overdue dose comes first, the earliest
    /// one; else the earliest due or coming dose.
    static func resolve(candidates: [Candidate], state: MedicationTodayState, now: Date) -> TodayMedicationLine {
        guard case let .confirmed(count) = state else { return .none }
        let slots = candidates.compactMap { slot(of: $0, now: now) }
        if let overdue = slots.filter(\.overdue).min(by: { $0.time < $1.time }) {
            return .overdue(name: overdue.name, since: overdue.time, openToday: count.open)
        }
        if let next = slots.min(by: { $0.time < $1.time }) {
            return .due(name: next.name, at: next.time, openToday: count.open)
        }
        return count.scheduled > 0 && count.open == 0 ? .allTaken : .none
    }

    /// The medication whose dose the line names: the same choice as
    /// ``resolve(candidates:state:now:)``, so "Genommen" takes the dose the
    /// row shows. `nil` without an open dose.
    static func medicationId(candidates: [Candidate], state: MedicationTodayState, now: Date) -> String? {
        guard case .confirmed = state else { return nil }
        let slots = candidates.compactMap { candidate in slot(of: candidate, now: now).map { (candidate, $0) } }
        let pick = slots.filter(\.1.overdue).min { $0.1.time < $1.1.time } ?? slots.min { $0.1.time < $1.1.time }
        return pick?.0.medicationId
    }

    private struct Slot {
        let name: String
        let time: Date
        let overdue: Bool
    }

    /// One medication's open dose: the resolved dose where the server sent
    /// one, else its own slot. `nil` without an open dose.
    private static func slot(of candidate: Candidate, now: Date) -> Slot? {
        if let tap = candidate.tapSlot {
            let isTap: (Date?) -> Bool = { $0.map { abs($0.timeIntervalSince(tap)) < 60 } ?? false }
            let phase = candidate.currentDose.flatMap { isTap($0.targetAt) ? MedicationHeroSection.livePhase($0, now: now) : nil }
            let isOverdue = phase.map { $0 == .overdue }
                ?? (candidate.tapIsOverdue || (candidate.nextDueOverdue && isTap(candidate.nextDueAt)))
            let since = isOverdue && phase != nil ? candidate.currentDose?.overdueSince : nil
            return Slot(name: candidate.name, time: since ?? tap, overdue: isOverdue)
        }
        if let dose = candidate.currentDose, let target = dose.targetAt {
            switch MedicationHeroSection.livePhase(dose, now: now) {
            case .overdue:
                return Slot(name: candidate.name, time: dose.overdueSince ?? target, overdue: true)
            case .due, .pending:
                return Slot(name: candidate.name, time: target, overdue: false)
            default:
                break
            }
        }
        guard let due = candidate.nextDueAt else { return nil }
        let overdue = candidate.nextDueOverdue && due <= now
        return Slot(name: candidate.name, time: due, overdue: overdue)
    }

    /// The words of the line; `nil` for ``none``.
    func text(time: (Date) -> String = { HLTimeFormat.time($0) }) -> String? {
        switch self {
        case let .due(name, at, open):
            Self.withRest(String(localized: "daily.morning.toDo.medication.dueAt \(name) \(time(at))"), open: open)
        case let .overdue(name, since, open):
            Self.withRest(String(localized: "daily.morning.toDo.medication.overdueSince \(name) \(time(since))"), open: open)
        case .allTaken:
            String(localized: "daily.morning.toDo.medication.allTaken")
        case .none:
            nil
        }
    }

    /// The count of open doses as an addition, only while more than one is open.
    private static func withRest(_ line: String, open: Int) -> String {
        open > 1 ? String(localized: "daily.morning.toDo.medication.withRest \(line) \(open)") : line
    }
}

extension MedicationsStore {
    /// The medications with a dose open today or since last evening, with what the server said
    /// about their next dose.
    var todayMedicationCandidates: [TodayMedicationLine.Candidate] {
        guard case let .confirmed(count) = todayState else { return [] }
        let doses = settledDoses()
        let open = count.openMedicationIds.union(openDosesOverMidnight().map(\.medicationId))
        return settlingNextDose(of: medications.filter { open.contains($0.id) })
            .map { medication in
                let tap = tapDose(for: medication).recorded
                return TodayMedicationLine.Candidate(
                    name: medication.name,
                    // A dose settled since the block was read is not the next.
                    currentDose: complianceCardSnapshots[medication.id]?.currentDose.flatMap { dose in
                        let done = dose.targetAt.map {
                            MedicationNextDose.isSettled($0, of: medication, by: doses, timeZone: profileTimeZone, now: .now)
                        }
                        return done == true ? nil : dose
                    },
                    nextDueAt: medication.nextDueAt,
                    nextDueOverdue: medication.hasOpenOverdueDose,
                    medicationId: medication.id,
                    tapSlot: tap?.slotAt,
                    tapIsOverdue: tap?.doseState?.phase(at: .now) == .overdue
                )
            }
    }

    /// The line "To do today" shows for the medications.
    func todayMedicationLine(now: Date = .now) -> TodayMedicationLine {
        TodayMedicationLine.resolve(candidates: todayMedicationCandidates, state: todayState, now: now)
    }

    /// The dose "Genommen" on "To do today" takes: today's open dose of the
    /// medication the line names, or last evening's past midnight
    /// (``MedicationTapDose``). `nil` where Home cannot take it in one step (an
    /// injection asks for its site, a medication without manual logging),
    /// then the intake sheet opens instead.
    func nextTakeableDose(now: Date = .now) -> MedicationIntake? {
        guard let id = TodayMedicationLine.medicationId(candidates: todayMedicationCandidates, state: todayState, now: now),
              let medication = medications.first(where: { $0.id == id }),
              MedicationDetailDoseActions.offersActions(medication),
              !medication.injectionSiteCaptureEnabled else { return nil }
        return tapDose(for: medication, now: now).recorded
    }
}
