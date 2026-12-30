import Foundation
@testable import HealthLog

/// **The reminders of a phone, as its own planner arms them.**
///
/// The doses come from ``MedicationReminderRunway`` (single occurrences) and
/// ``MedicationRecurrenceEngine`` (repeating triggers), a taken one is closed
/// by ``MedicationReminderCompletion/eventsToComplete(events:slots:deviceTimeZone:accountTimeZone:)``
/// for good, as SpeziScheduler does it, and one taken back is put back by
/// ``MedicationReminderReopen``. A test asks what rings, not what the store
/// believes.
final class ReminderDesk {
    /// What rings once more for a dose taken back.
    private(set) var oneOffs: Set<MedicationReminderReopen.Slot> = []
    private var events: [MedicationReminderCompletion.ReminderEvent] = []
    private var completed: Set<Int> = []
    private var silenced: Set<MedicationReminderReopen.Slot> = []
    private var armed: Set<MedicationReminderReopen.Slot> = []
    private let clock: MedicationReminderClock

    /// The task each single occurrence belongs to, as the scheduler names it.
    private var tasks: [String: Int] = [:]
    /// The medications with critical alarms, and what those are; `nil` before
    /// the first pass.
    private(set) var alarms: [String: [CriticalMedAlarmRouting.PlannedAlarm]]?
    private var covered: Set<MedicationReminderReopen.Slot> = []

    init(medications: [Medication], now: Date, clock: MedicationReminderClock) {
        self.clock = clock
        let runways = MedicationReminderRunway.plan(for: medications, now: now, clock: clock, budget: 48).runways
        for medication in medications {
            let context = MedicationRecurrenceEngine.Context(medication: medication, timeZone: clock.account, now: now)
            for (index, entry) in medication.schedule.entries.enumerated()
                where runways[.init(medicationID: medication.id, entryIndex: index)] == nil
            {
                for slot in MedicationRecurrenceEngine.occurrences(
                    in: now ... now.addingTimeInterval(10 * 24 * 3600), entry: entry, context: context
                ) {
                    events.append(.init(index: events.count, medicationId: medication.id, start: clock.rings(for: slot.at)))
                }
            }
        }
        replan(medications, now: now)
    }

    /// One reconcile of the scheduler: a task whose dose changed is a new one,
    /// open even if the dose was closed under its former name.
    func replan(_ medications: [Medication], now: Date) {
        var next: [String: Int] = [:]
        for (key, runway) in MedicationReminderRunway.plan(for: medications, now: now, clock: clock, budget: 48).runways {
            for (index, dose) in runway.doses.enumerated() {
                let name = "\(key.medicationID)-e\(key.entryIndex)-once-\(index)"
                if let kept = tasks[name], events[kept].plannedSlot == dose.slot {
                    next[name] = kept
                } else {
                    next[name] = events.count
                    events.append(.init(
                        index: events.count, medicationId: key.medicationID, start: dose.rings, plannedSlot: dose.slot
                    ))
                }
            }
        }
        // A task that is gone rings no more.
        completed.formUnion(Set(tasks.values).subtracting(next.values))
        tasks = next
    }

    /// One pass of the critical alarms; `medications` are theirs, and nothing
    /// else reminds of those.
    func setAlarms(_ medications: [Medication], resolved: [MedicationReminderCompletion.ResolvedSlot] = [], now: Date) {
        alarms = Dictionary(uniqueKeysWithValues: medications.map { medication in
            (medication.id, CriticalMedAlarmRouting.plannedAlarms(
                for: medication, now: now, timeZone: clock.account, resolvedSlots: resolved, deviceTimeZone: clock.device
            ))
        })
        completed.formUnion(events.filter { alarms?[$0.medicationId] != nil }.map(\.index))
    }

    /// One check of ``MedicationReminderCover``. `held`: whether the system
    /// already holds the notifications of the scheduler.
    func settle(now: Date, held: Bool = true) {
        let change = MedicationReminderCover.check(
            armed: armed, covered: covered,
            others: .init(events: held ? events.filter { !completed.contains($0.index) } : [], alarms: alarms), now: now, clock: clock
        )
        covered = change.covered
        oneOffs.subtract(change.withdraw)
        oneOffs.formUnion(change.arm)
    }

    /// One pass of `AppContainer.wireReminderCompletion`.
    func pass(_ known: MedicationReminderReopen.Known, now: Date) {
        completed.formUnion(MedicationReminderCompletion.eventsToComplete(
            events: events.filter { !completed.contains($0.index) }, slots: known.resolved,
            deviceTimeZone: clock.device, accountTimeZone: clock.account
        ))
        let plan = MedicationReminderReopen.plan(known, silenced: silenced, armed: armed, now: now, clock: clock)
        (silenced, armed) = (plan.silenced, plan.armed)
        covered = covered.intersection(armed).subtracting(plan.schedule)
        oneOffs.subtract(plan.remove)
        oneOffs.formUnion(plan.schedule)
    }

    /// How often the phone rings for the dose of `slot`.
    func rings(_ medicationId: String, at slot: Date) -> Int {
        let planned = events.filter {
            !completed.contains($0.index) && $0.medicationId == medicationId
                && abs(($0.plannedSlot ?? clock.slot(ringing: $0.start)).timeIntervalSince(slot)) < 60
        }
        return planned.count + alarmRings(medicationId, at: slot)
            + oneOffs.count { $0.medicationId == medicationId && abs($0.scheduledAt.timeIntervalSince(slot)) < 60 }
    }

    private func alarmRings(_ medicationId: String, at slot: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = clock.device
        let ring = clock.rings(for: slot), weekday = calendar.component(.weekday, from: ring) - 1
        return (alarms?[medicationId] ?? []).count { alarm in
            switch alarm {
            case let .fixed(at, _): abs(at.timeIntervalSince(ring)) < 60
            case let .weekly(weekly):
                calendar.date(bySettingHour: weekly.hour, minute: weekly.minute, second: 0, of: ring) == ring
                    && (weekly.weekdays.isEmpty || weekly.weekdays.map(\.rawValue).contains(weekday))
            }
        }
    }
}
