import Foundation

/// **One row of a plan with several rhythms, as the person edits it** (#283).
///
/// The edit names what the row screen can show: how often, and at which times.
/// ``applied(to:)`` puts exactly the changed half into the stored row and
/// leaves the rest of it alone: its name, its dose, its units, its grace, and
/// the rule itself while only a time moved.
struct MedicationPlanRowEdit: Equatable {
    var kind: CadenceKind
    var sub: CadenceSubControls
    var times: [TimeOfDay]

    /// What one row of several can be. One-time and as-needed belong to the
    /// whole medication.
    static let kinds: [CadenceKind] = CadenceKind.allCases.filter { $0 != .oneShot && $0 != .asNeeded }

    /// A new row: daily at noon, until the person says otherwise.
    static func new(now: Date = .now) -> Self {
        Self(kind: .daily, sub: .makeDefault(now: now), times: [TimeOfDay(hour: 12, minute: 0)])
    }

    init(kind: CadenceKind, sub: CadenceSubControls, times: [TimeOfDay]) {
        self.kind = kind
        self.sub = sub
        self.times = times
    }

    /// The row as it opens; `nil` for a row that is not planned (as needed).
    init?(_ row: MedicationScheduleDTO, now: Date = .now) {
        let entry = ScheduleEntry.fromDTO(row, oneShot: false)
        guard entry.cadence != .asNeeded else { return nil }
        let read = MedicationCadenceLogic.infer(cadence: entry.cadence, now: now)
        guard Self.kinds.contains(read.kind) else { return nil }
        self.init(kind: read.kind, sub: read.sub, times: entry.effectiveTimes)
    }

    private var rhythm: CadenceValue {
        MedicationCadenceLogic.encode(kind, sub)
    }

    private var timeKeys: [String] {
        Array(Set(times)).sorted().map(MedicationFormLogic.formatTime)
    }

    func changes(_ opened: Self) -> Bool {
        !keepsRhythm(opened) || timeKeys != opened.timeKeys
    }

    func keepsRhythm(_ opened: Self) -> Bool {
        rhythm == opened.rhythm
    }

    /// A row the server takes: at least one time, no more than the rhythm
    /// allows, none twice.
    var isComplete: Bool {
        !times.isEmpty && times.count <= MedicationCadenceLogic.maxTimes(for: kind) && Set(times).count == times.count
    }

    /// The rule of a row this page shows but does not change: a new rhythm
    /// would drop the part the app cannot read (the 15th, an end date).
    static func fixedRhythm(of row: MedicationScheduleDTO) -> String? {
        let entry = ScheduleEntry.fromDTO(row, oneShot: false)
        return entry.unreadRule.flatMap { _ in MedicationRhythmText.own(entry) }
    }

    /// The stored row with this edit in it.
    func applied(to stored: MedicationScheduleDTO, opened: Self) -> MedicationScheduleDTO {
        let keepsRhythm = keepsRhythm(opened)
        let keepsTimes = timeKeys == opened.timeKeys
        // New counts of a cycle keep the rule inside it (a cycle of weekdays).
        let keepsRule = keepsRhythm || (kind == .cyclic && opened.kind == .cyclic)
        let value = rhythm
        let times = keepsTimes ? stored.timesOfDay : timeKeys
        return MedicationScheduleDTO(
            // The server pulls the window to the times once one lies outside.
            windowStart: stored.windowStart,
            windowEnd: stored.windowEnd,
            label: stored.label,
            dose: stored.dose,
            unitsPerDose: stored.unitsPerDose,
            resolvedUnitsPerDose: stored.resolvedUnitsPerDose,
            daysOfWeek: keepsRule ? stored.daysOfWeek : nil,
            timesOfDay: times,
            rrule: keepsRule ? stored.rrule : value.rrule,
            rollingIntervalDays: keepsRule ? stored.rollingIntervalDays : value.rollingIntervalDays,
            reminderGraceMinutes: stored.reminderGraceMinutes,
            cyclicOnWeeks: keepsRhythm ? stored.cyclicOnWeeks : value.cyclicOnWeeks,
            cyclicOffWeeks: keepsRhythm ? stored.cyclicOffWeeks : value.cyclicOffWeeks,
            scheduleType: keepsRhythm ? stored.scheduleType : (kind == .cyclic ? .cyclic : .scheduled),
            doseWindows: keepsTimes
                ? stored.doseWindows
                : MedicationCadenceLogic.echoDoseWindows(stored.doseWindows, surviving: timeKeys)
        )
    }

    /// A row of its own for this edit. Name, dose and units are the
    /// medication's.
    var asNewRow: MedicationScheduleDTO {
        let value = rhythm
        return MedicationScheduleDTO(
            windowStart: timeKeys.first ?? "12:00",
            windowEnd: timeKeys.last ?? "12:00",
            timesOfDay: timeKeys,
            rrule: value.rrule,
            rollingIntervalDays: value.rollingIntervalDays,
            cyclicOnWeeks: value.cyclicOnWeeks,
            cyclicOffWeeks: value.cyclicOffWeeks,
            scheduleType: kind == .cyclic ? .cyclic : .scheduled
        )
    }

    /// The times of this row that another row may dose at on the same day.
    ///
    /// The server counts two rows of one minute as one dose, so one of the two
    /// would vanish. Weekday rows are compared day by day (Monday to Friday
    /// and the weekend may share 08:00); every other rhythm can meet any day.
    func clashes(with others: [MedicationScheduleDTO]) -> Set<TimeOfDay> {
        let mine = MedicationCadenceLogic.weekdays(kind, sub)
        var clashing: Set<TimeOfDay> = []
        for row in others {
            let entry = ScheduleEntry.fromDTO(row, oneShot: false)
            guard entry.cadence != .asNeeded, !Self.weekdays(entry.cadence).isDisjoint(with: mine) else { continue }
            clashing.formUnion(Set(entry.effectiveTimes).intersection(times))
        }
        return clashing
    }

    private static func weekdays(_ cadence: Cadence) -> Set<Weekday> {
        let all = Set(Weekday.allCases)
        switch cadence {
        case let .weekdays(days), let .everyNWeeks(_, days): return days.isEmpty ? all : days
        case let .legacy(days, _): return days.flatMap { $0.isEmpty ? nil : $0 } ?? all
        default: return all
        }
    }
}

extension MedicationCadenceLogic {
    /// The picker selection of one schedule row on its own.
    static func infer(
        cadence: Cadence,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> (kind: CadenceKind, sub: CadenceSubControls) {
        inferFromCadence(cadence, sub: .makeDefault(now: now), now: now, calendar: calendar)
    }

    /// The days of the week a picked rhythm can fall on.
    static func weekdays(_ kind: CadenceKind, _ sub: CadenceSubControls) -> Set<Weekday> {
        switch kind {
        case .weekdays, .everyNWeeks: sub.weekdays.isEmpty ? [.mon] : sub.weekdays
        default: Set(Weekday.allCases)
        }
    }
}

/// What to do with one row of the plan.
enum MedicationPlanChange: Equatable {
    case edit(index: Int, MedicationPlanRowEdit)
    case add(MedicationPlanRowEdit)
    case remove(index: Int)
}

extension MedicationPlanRows {
    /// Why a change is not written.
    enum Refusal: Error, Equatable {
        /// Another row doses at this time on the same day.
        case clash
        /// Nothing to write, or a row the server would refuse.
        case incomplete
        /// The last planned row stays: a plan without one is no plan.
        case lastRow
    }

    /// The rows with one change in them; every other row as it was.
    func applying(_ change: MedicationPlanChange, now: Date = .now) throws(Refusal) -> Self {
        var next = self
        switch change {
        case let .edit(index, edit):
            guard rows.indices.contains(index), let opened = MedicationPlanRowEdit(rows[index], now: now),
                  edit.isComplete, edit.changes(opened),
                  edit.keepsRhythm(opened) || MedicationPlanRowEdit.fixedRhythm(of: rows[index]) == nil else { throw .incomplete }
            guard edit.clashes(with: rowsWithout(index)).isEmpty else { throw .clash }
            next.rows[index] = edit.applied(to: rows[index], opened: opened)
        case let .add(edit):
            guard edit.isComplete else { throw .incomplete }
            guard edit.clashes(with: rows).isEmpty else { throw .clash }
            next.rows.append(edit.asNewRow)
        case let .remove(index):
            guard canRemove(index) else { throw .lastRow }
            next.rows.remove(at: index)
        }
        return next
    }

    /// A row may go while another planned one stays.
    func canRemove(_ index: Int) -> Bool {
        rows.indices.contains(index) && rowsWithout(index).contains { $0.scheduleType != .prn }
    }

    private func rowsWithout(_ index: Int) -> [MedicationScheduleDTO] {
        rows.enumerated().filter { $0.offset != index }.map(\.element)
    }
}
