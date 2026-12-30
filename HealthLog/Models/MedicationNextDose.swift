import Foundation

/// A dose somebody took care of: taken or skipped, here or elsewhere, sent or
/// still waiting to be sent.
public struct MedicationSettledDose: Sendable, Hashable {
    public let medicationId: String
    /// The slot it counts for; the moment of the take for one without a slot.
    public let slotAt: Date
    public let takenAt: Date?
    public let wasTaken: Bool
    /// A take no slot was named for (an extra dose). It settles a slot only
    /// when it stands on it to the minute.
    public let isExtra: Bool

    public init(medicationId: String, slotAt: Date, takenAt: Date? = nil, wasTaken: Bool = true, isExtra: Bool = false) {
        self.medicationId = medicationId
        self.slotAt = slotAt
        self.takenAt = takenAt
        self.wasTaken = wasTaken
        self.isExtra = isExtra
    }

    /// A taken or skipped row of the today list; `nil` for an open one.
    public init?(row: MedicationIntake) {
        guard row.status == .taken || row.status == .skipped else { return nil }
        self.init(
            medicationId: row.medicationId, slotAt: row.doseState?.slotInstant ?? row.scheduledAt,
            takenAt: row.takenAt, wasTaken: row.status == .taken, isExtra: row.namesNoSlot
        )
    }
}

public extension MedicationIntake {
    /// The shape of a take without a slot: filed under the moment it was
    /// taken, and no slot named (server `toResolvedSlotMark`).
    var namesNoSlot: Bool {
        status == .taken && doseState?.slotInstant == nil && takenAt == scheduledAt
    }
}

/// **The one rule for a medication's next dose.**
///
/// 1. The server names it (`nextDueAt`, else the current dose), unless that
///    very slot is settled: taken or skipped, early too, on another device
///    too, and also while the write still waits in the queue.
/// 2. If it is settled, or the server names none, the next dose is the first
///    one of the plan after now that is not settled.
/// 3. A settled dose stands for one slot, the nearest within five minutes; an
///    extra dose for none. Taking it back opens the slot, and the server's
///    word counts again.
///
/// Every surface reads its medications through ``settling(_:doses:openSlots:timeZone:now:)``,
/// so none of them finds a `nextDueAt` or an overdue flag about a dose that is
/// done.
public enum MedicationNextDose {
    /// How far a settled dose may lie from the slot it stands for.
    static let reach = ResolvedReminderPlan.driftTolerance
    private static let sameSlot: TimeInterval = 60
    /// Doses settled ahead of time that are passed over at most.
    private static let maxSettledAhead = 64

    /// The dose to name. `medication` may come straight from the list or from
    /// ``settling(_:doses:openSlots:timeZone:now:)``.
    public static func next(
        medication: Medication,
        currentDose: ComplianceCurrentDose? = nil,
        settled: [MedicationSettledDose] = [],
        timeZone: TimeZone,
        now: Date,
        serverNamesDose: Bool = MedicationCapabilities.isOpen(.currentDoseOpenSlot)
    ) -> Date? {
        let medication = settling(medication, doses: settled, timeZone: timeZone, now: now, serverNamesDose: serverNamesDose)
        if let due = medication.nextDueAt, due > now || medication.hasOpenOverdueDose { return due }
        // Since server #1641 a `nextDueAt` behind without the flag is the dose
        // inside its on-time window. The current dose is the fresher read.
        if serverNamesDose {
            if let slot = currentDose?.targetAt {
                if !isSettled(slot, of: medication, by: settled, timeZone: timeZone, now: now) { return slot }
            } else if let slot = medication.nextDueAt,
                      planned(after: slot, medication: medication, settled: settled, timeZone: timeZone, now: now).map({ $0 > now }) ?? true
            {
                return slot
            }
        }
        return planned(after: now, medication: medication, settled: settled, timeZone: timeZone, now: now)
            ?? todayWithoutAnchor(medication, settled: settled, timeZone: timeZone, now: now)
    }

    /// The first dose on `day` or later, whatever is open before it: the
    /// server may still name noon's while midnight's is minutes away. An open
    /// dose of a rolling plan leaves none, the one after it counts from its take.
    static func first(
        from day: Date, medication: Medication, settled: [MedicationSettledDose], timeZone: TimeZone
    ) -> Date? {
        let eve = day.addingTimeInterval(-1)
        var medication = medication
        if let due = medication.nextDueAt, due < day, !isSettled(due, of: medication, by: settled, timeZone: timeZone, now: eve) {
            guard rolling(medication) == nil else { return nil }
            medication.nextDueAt = nil
            medication.nextDueOverdue = false
        }
        return next(medication: medication, settled: settled, timeZone: timeZone, now: eve).flatMap { $0 >= day ? $0 : nil }
    }

    /// A rolling plan without a start, a day it was added and a take has no
    /// day to count from. Its first dose is today's, as today's list has it,
    /// and it stays that one after its time; skipped, the plan counts on.
    private static func todayWithoutAnchor(
        _ medication: Medication, settled: [MedicationSettledDose], timeZone: TimeZone, now: Date
    ) -> Date? {
        guard medication.startsOn == nil, medication.createdAt == nil, medication.lastTakenAt == nil else { return nil }
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now).withoutServerNextDue
        return medication.schedule.entries.filter { $0.unreadRule == nil }.compactMap { entry -> Date? in
            guard case .rolling = entry.cadence,
                  let slot = MedicationRecurrenceEngine.occurrences(in: .distantPast ... now, entry: entry, context: context).first?.at else { return nil }
            guard isSettled(slot, of: medication, by: settled, timeZone: timeZone, now: now) else { return slot }
            return planned(after: now, medication: medication, settled: settled, timeZone: timeZone, now: now, settledSlot: slot)
        }.min()
    }

    /// `medication` as the surfaces read it: a `nextDueAt` about a settled
    /// dose gives way to the plan's next open one, and is not overdue. The last
    /// take and today's count know the doses the list was read without.
    ///
    /// `openSlots` are doses today's list holds open. One still ahead that lies
    /// before the server's date was taken back after the list was read.
    /// `reopened` are those whose take was deleted here: one of a rolling plan
    /// is owed past its time too, as the server names it once it knows.
    public static func settling(
        _ medication: Medication,
        doses: [MedicationSettledDose],
        openSlots: [Date] = [],
        reopened: [Date] = [],
        timeZone: TimeZone,
        now: Date,
        serverNamesDose: Bool = MedicationCapabilities.isOpen(.currentDoseOpenSlot)
    ) -> Medication {
        let own = doses.filter { $0.medicationId == medication.id }
        var result = medication
        if let take = own.filter(\.wasTaken).compactMap(\.takenAt).filter({ $0 <= now }).max() {
            result.lastTakenAt = max(take, medication.lastTakenAt ?? take)
        }
        if let counted = medication.todayEventCount {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            result.todayEventCount = max(counted, slotCount(own.filter { calendar.isDate($0.slotAt, inSameDayAs: now) }))
        }
        let counted = countedOn(
            from: medication, to: result, settled: own, timeZone: timeZone, now: now, serverNamesDose: serverNamesDose
        )
        guard let due = medication.nextDueAt else {
            // The server named none, its last dose was missed: one the new
            // take leaves open behind its time is the next again.
            return counted.flatMap { ($0.nextDueAt ?? .distantFuture) <= now && medication.countsAsActive ? $0 : nil } ?? result
        }
        if let counted {
            result = counted
        } else if let done = settling(due, of: medication, by: own, timeZone: timeZone, now: now) {
            result.nextDueAt = planned(
                after: now, medication: result, settled: own, timeZone: timeZone, now: now, anchor: done.wasTaken ? done.takenAt : nil,
                settledSlot: due
            )
            result.nextDueOverdue = false
        } else if due > now, let owed = reopened.filter({ isStillOwed($0, of: medication, timeZone: timeZone, now: now) }).max() {
            result.nextDueAt = owed
            result.nextDueOverdue = !serverNamesDose || isPastItsWindow(owed, of: medication, timeZone: timeZone, now: now)
        } else if due > now, let open = openSlots.filter({ $0 > now && $0 < due.addingTimeInterval(-sameSlot) }).min(),
                  !isSettled(open, of: medication, by: own, timeZone: timeZone, now: now)
        {
            result.nextDueAt = open
        }
        return result
    }

    /// A rolling plan counts from the last take, whatever slot that one was
    /// filed under (server `lastIntake`). One the server's date does not know
    /// yet (`listed` against `known`) moves it: every seven days, taken two
    /// days late in the queue, is five days from the old date and seven from
    /// the take. A take from before the course starts moves nothing.
    ///
    /// Entered for a day long gone, the take may leave the next dose behind
    /// its time. It is named while it can be taken, as on the server.
    private static func countedOn(
        from listed: Medication, to known: Medication, settled: [MedicationSettledDose], timeZone: TimeZone, now: Date,
        serverNamesDose: Bool
    ) -> Medication? {
        let isRolling = !listed.schedule.entries.isEmpty && listed.schedule.entries.allSatisfy {
            if case .rolling = $0.cadence { true } else { false }
        }
        guard isRolling, let take = known.lastTakenAt,
              listed.lastTakenAt.map({ take.timeIntervalSince($0) >= sameSlot }) ?? true else { return nil }
        let behind = openBehind(now, after: take, medication: known, settled: settled, timeZone: timeZone)
        let next = behind ?? planned(after: now, medication: known, settled: settled, timeZone: timeZone, now: now)
        if let next, let start = listed.startsOn, next < start { return nil }
        var result = known
        result.nextDueAt = next
        result.nextDueOverdue = behind.map {
            !serverNamesDose || isPastItsWindow($0, of: known, timeZone: timeZone, now: now)
        } ?? false
        return result
    }

    /// The rolling plan's dose after `take` whose time has passed and that can
    /// still be taken.
    private static func openBehind(
        _ now: Date, after take: Date, medication: Medication, settled: [MedicationSettledDose], timeZone: TimeZone
    ) -> Date? {
        guard take < now, let rolling = rolling(medication) else { return nil }
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now).withoutServerNextDue
        return MedicationRecurrenceEngine.occurrences(in: take ... now, entry: rolling.entry, context: context).map(\.at).last {
            now <= band(of: $0, rolling, timeZone: timeZone).missed
                && !isSettled($0, of: medication, by: settled, timeZone: timeZone, now: now)
        }
    }

    // MARK: - A rolling plan's dose behind its time

    /// The days between two doses of a rolling plan and its entry; `nil` for
    /// every other plan.
    private static func rolling(_ medication: Medication) -> (days: Int, entry: ScheduleEntry)? {
        medication.schedule.entries.lazy.filter { $0.unreadRule == nil }.compactMap { entry in
            if case let .rolling(days) = entry.cadence, days > 0 { (days, entry) } else { nil }
        }.first
    }

    /// When the dose of a rolling plan at `slot` turns overdue and when it is
    /// missed (server `dose-window-defaults.ts`): an hour and three more for a
    /// daily one, a day and four more for the others. A window of its own ends
    /// the first part.
    private static func band(
        of slot: Date,
        _ rolling: (days: Int, entry: ScheduleEntry),
        timeZone: TimeZone
    ) -> (overdue: Date, missed: Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let isDaily = rolling.days == 1
        let clock = calendar.dateComponents([.hour, .minute], from: slot)
        let window = rolling.entry.doseWindows?.first {
            let time = TimeOfDay.parse($0.timeOfDay)
            return time?.hour == clock.hour && time?.minute == clock.minute
        }.flatMap { TimeOfDay.parse($0.end) }.flatMap {
            calendar.date(bySettingHour: $0.hour, minute: $0.minute, second: 0, of: slot)
        }.flatMap { $0 >= slot ? $0 : nil }
        let end = window ?? calendar.date(byAdding: isDaily ? .hour : .day, value: 1, to: slot) ?? slot
        return (end, calendar.date(byAdding: isDaily ? .hour : .day, value: isDaily ? 3 : 4, to: end) ?? end)
    }

    /// Whether a rolling plan's dose at `slot`, whose take is being deleted,
    /// can still be taken. A take that belongs to a later dose already moved
    /// the plan on.
    static func isStillOwed(_ slot: Date, of medication: Medication, timeZone: TimeZone, now: Date) -> Bool {
        guard slot <= now, let rolling = rolling(medication),
              now <= band(of: slot, rolling, timeZone: timeZone).missed else { return false }
        let nextStarts = slot.addingTimeInterval(rolling.days == 1 ? 23 * 3600 : Double(rolling.days - 1) * 24 * 3600)
        return medication.lastTakenAt.map { $0 < nextStarts } ?? true
    }

    /// Overdue rather than due. Before the server told the two apart (#1641)
    /// every open dose behind its time came with the flag, and without it none
    /// is named.
    private static func isPastItsWindow(_ slot: Date, of medication: Medication, timeZone: TimeZone, now: Date) -> Bool {
        guard let rolling = rolling(medication) else { return true }
        return now > band(of: slot, rolling, timeZone: timeZone).overdue
    }

    /// Whether `slot` shows the time of a rolling plan's dose. Its day follows
    /// from the take before, which nobody here knows once the last one is
    /// deleted; an extra dose stands on the moment it was taken.
    static func isOnRollingClock(_ slot: Date, of medication: Medication, timeZone: TimeZone) -> Bool {
        guard let entry = rolling(medication)?.entry else { return false }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let time = entry.timesOfDay.first ?? entry.windowStart
        let clock = calendar.dateComponents([.hour, .minute], from: slot)
        return clock.hour == time.hour && clock.minute == time.minute
    }

    /// One slot counts once: today's list and the slots of other days may both
    /// hold it.
    private static func slotCount(_ doses: [MedicationSettledDose]) -> Int {
        doses.map(\.slotAt).sorted().reduce(into: [Date]()) { slots, slot in
            if slots.last.map({ slot.timeIntervalSince($0) >= sameSlot }) ?? true { slots.append(slot) }
        }.count
    }

    /// Whether the plan has a dose at `slot`, to the minute.
    static func isPlanned(_ slot: Date, of medication: Medication, timeZone: TimeZone, now: Date) -> Bool {
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now).withoutServerNextDue
        let minute = slot.addingTimeInterval(1 - sameSlot) ... slot.addingTimeInterval(sameSlot - 1)
        return medication.schedule.entries.contains {
            !MedicationRecurrenceEngine.occurrences(in: minute, entry: $0, context: context).isEmpty
        }
    }

    /// ``isPlanned(_:of:timeZone:now:)``, or the dose the settled medication
    /// names: a rolling plan still counts from the take that is being deleted.
    static func isExpected(_ slot: Date, of medication: Medication, timeZone: TimeZone, now: Date) -> Bool {
        isPlanned(slot, of: medication, timeZone: timeZone, now: now)
            || medication.nextDueAt.map { abs($0.timeIntervalSince(slot)) < sameSlot } ?? false
    }

    /// Whether `slot` of `medication` is settled.
    static func isSettled(
        _ slot: Date, of medication: Medication, by doses: [MedicationSettledDose], timeZone: TimeZone, now: Date
    ) -> Bool {
        settling(slot, of: medication, by: doses, timeZone: timeZone, now: now) != nil
    }

    /// The dose that settles `slot`. One that lies off it counts only when no
    /// other dose of the plan is nearer: two doses can be minutes apart.
    private static func settling(
        _ slot: Date, of medication: Medication, by doses: [MedicationSettledDose], timeZone: TimeZone, now: Date
    ) -> MedicationSettledDose? {
        let near = doses
            .filter { $0.medicationId == medication.id }
            .map { (dose: $0, gap: abs($0.slotAt.timeIntervalSince(slot))) }
        if let exact = near.filter({ $0.gap < sameSlot }).min(by: { $0.gap < $1.gap }) { return exact.dose }
        let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now).withoutServerNextDue
        return near.first { candidate in
            guard candidate.gap <= reach, !candidate.dose.isExtra else { return false }
            let anchor = candidate.dose.slotAt
            return !medication.schedule.entries.contains { entry in
                MedicationRecurrenceEngine.occurrences(
                    in: anchor.addingTimeInterval(-reach) ... anchor.addingTimeInterval(reach), entry: entry, context: context
                ).contains { abs($0.at.timeIntervalSince(anchor)) < candidate.gap && abs($0.at.timeIntervalSince(slot)) >= sameSlot }
            }
        }?.dose
    }

    /// The plan's first dose after `after` that is not settled. A rule the app
    /// reads only in part names none: a wrong time is worse than no time.
    ///
    /// With `settledSlot` (the server's own, now done) a rolling plan counts on
    /// from the take (`anchor`), or from the slot itself after a skip.
    private static func planned(
        after: Date,
        medication: Medication,
        settled: [MedicationSettledDose],
        timeZone: TimeZone,
        now: Date,
        anchor: Date? = nil,
        settledSlot: Date? = nil
    ) -> Date? {
        let base = MedicationRecurrenceEngine.Context(medication: medication, timeZone: timeZone, now: now).withoutServerNextDue
        return medication.schedule.entries.filter { $0.unreadRule == nil }.compactMap { entry -> Date? in
            var context = base
            if case .rolling = entry.cadence, let settledSlot { context = base.counting(from: anchor ?? settledSlot) }
            var cursor = after
            for _ in 0 ..< maxSettledAhead {
                guard let slot = MedicationRecurrenceEngine.nextOccurrence(after: cursor, entry: entry, context: context)?.at else { return nil }
                guard isSettled(slot, of: medication, by: settled, timeZone: timeZone, now: now) else { return slot }
                if case .rolling = entry.cadence { context = context.counting(from: slot) }
                cursor = slot
            }
            return nil
        }.min()
    }
}

private extension MedicationRecurrenceEngine.Context {
    func counting(from intake: Date) -> Self {
        Self(
            startsOn: startsOn, endsOn: endsOn, oneShot: oneShot, createdAt: createdAt,
            lastIntakeAt: intake, timeZone: timeZone, serverNextDueAt: serverNextDueAt
        )
    }
}
