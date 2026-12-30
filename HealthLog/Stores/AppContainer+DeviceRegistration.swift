import Foundation

#if canImport(UserNotifications) && canImport(UIKit)

    extension AppContainer {
        /// Contract 1.3: every `POST /api/devices` of a device that reminds
        /// itself names how far its local plan reaches (`localRunwayUntil`),
        /// from the same plan the reminders are armed by.
        func wireDeviceLocalRunway() {
            notifications.localRunwayCoverageEnd = { [weak medicationsStore] now in
                MedicationReminderRunway.plan(for: medicationsStore?.dueMedications ?? [], now: now).coverageEnd
            }
        }
    }

#endif
