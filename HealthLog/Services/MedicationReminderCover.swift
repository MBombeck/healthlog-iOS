import Foundation

/// **One dose, one reminder.**
///
/// A dose taken back rings through a one-off notification
/// (``MedicationReminderReopen``), because its regular reminder is closed for
/// good. The regular one can come back all the same: a critical alarm is
/// planned anew with every change, and a plan that counts from the last intake
/// gives its doses new tasks when the intake goes. Then both would ring.
///
/// The one-off is armed first and at once. Only when another reminder is seen
/// to be planned for the dose does it step back, and it returns as soon as that
/// one is gone. Whatever cannot be told leaves things as they are: ringing
/// twice is a nuisance, not ringing is a missed dose.
enum MedicationReminderCover {
    typealias Slot = MedicationReminderReopen.Slot

    /// What else is planned to ring.
    struct Others {
        /// The scheduler's reminders that are not closed and that the system
        /// really holds a notification for.
        var events: [MedicationReminderCompletion.ReminderEvent] = []
        /// The critical alarms that were set; `nil` before this process has
        /// planned any.
        var alarms: [String: [CriticalMedAlarmRouting.PlannedAlarm]]?
    }

    /// What one check does to the one-off reminders.
    struct Change: Equatable {
        var withdraw: [Slot] = []
        var arm: [Slot] = []
        /// The doses another reminder rings for after this check.
        var covered: Set<Slot> = []
    }

    /// Whether something else rings for the dose; `nil` when nobody can say.
    static func rings(for slot: Slot, others: Others, clock: MedicationReminderClock) -> Bool? {
        let reach = MedicationReminderCompletion.driftTolerance
        let isPlanned = others.events.contains { event in
            event.medicationId == slot.medicationId
                && abs((event.plannedSlot ?? clock.slot(ringing: event.start)).timeIntervalSince(slot.scheduledAt)) <= reach
        }
        if isPlanned { return true }
        guard let alarms = others.alarms else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = clock.device
        let ring = calendar.dateComponents([.weekday, .hour, .minute], from: clock.rings(for: slot.scheduledAt))
        return (alarms[slot.medicationId] ?? []).contains { alarm in
            switch alarm {
            case let .fixed(_, planned):
                abs(planned.timeIntervalSince(slot.scheduledAt)) <= reach
            case let .weekly(weekly):
                weekly.hour == ring.hour && weekly.minute == ring.minute
                    && (weekly.weekdays.isEmpty || weekly.weekdays.contains { $0.rawValue + 1 == ring.weekday })
            }
        }
    }

    /// `armed` are the doses a one-off stands for, `covered` those of them
    /// whose one-off stepped back at an earlier check.
    static func check(
        armed: Set<Slot>, covered: Set<Slot>, others: Others, now: Date, clock: MedicationReminderClock
    ) -> Change {
        var change = Change(covered: covered.intersection(armed))
        for slot in armed.sorted(by: { $0.scheduledAt < $1.scheduledAt }) where clock.rings(for: slot.scheduledAt) > now {
            guard let rings = rings(for: slot, others: others, clock: clock) else { continue }
            if rings, change.covered.insert(slot).inserted {
                change.withdraw.append(slot)
            } else if !rings, change.covered.remove(slot) != nil {
                change.arm.append(slot)
            }
        }
        return change
    }
}
