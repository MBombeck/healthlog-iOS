import Foundation
#if canImport(Spezi) && canImport(SpeziScheduler)
    @_spi(APISupport) import Spezi
    import SpeziScheduler
#endif

extension MedicationReminderCover {
    /// What the last pass of the critical alarms set; `nil` before the first.
    @MainActor static var alarms: [String: [CriticalMedAlarmRouting.PlannedAlarm]]?

    /// The check of the app, set where the reminders are wired. Runs after
    /// every pass that may have planned a reminder of its own.
    @MainActor static var onPlanned: (@MainActor () async -> Void)?
}

#if canImport(Spezi) && canImport(SpeziScheduler)
    import UserNotifications

    extension MedicationReminderCover {
        /// SpeziScheduler takes every request back and adds them again one by
        /// one, on its own time. A check that comes too early leaves the
        /// one-off armed, and the next one settles it.
        static let refreshTakes: Duration = .seconds(3)

        /// Withdraws the one-off of a dose something else rings for, and arms
        /// it again once nothing does.
        @MainActor
        static func settle(medicationsStore: MedicationsStore) async {
            guard !MedicationReminderReopen.armedSlots.isEmpty else { return }
            let held = await Set(UNUserNotificationCenter.current().pendingNotificationRequests().map(\.identifier))
            guard medicationsStore.localPlanningGate?() ?? true else { return }
            // Read after the wait, together with the decision: a dose taken in
            // between is no longer armed.
            let events = MedicationReminderCompletion.heldReminders(
                around: MedicationReminderReopen.armedSlots.map(\.scheduledAt), held: held
            )
            let change = MedicationReminderReopen.check(others: Others(events: events, alarms: alarms), now: .now)
            MedicationReminderReopen.apply(
                .init(schedule: change.arm, remove: change.withdraw), medications: medicationsStore.medications
            )
        }
    }
#endif
