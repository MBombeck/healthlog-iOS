import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

/// **#324: which pile a notification belongs to, and what comes first.**
///
/// Notification Center piles up what shares a thread, and the summary puts
/// the higher relevance on top. Every notification goes through here, the
/// local ones and the ones the extension opens. The server names its threads
/// after the event (`thread-id` is the `eventType`), so the local ones use the
/// same names and land on the same pile. A dose is the exception: its pile is
/// the medication, for the server's reminders as well.
///
/// Sound, interruption level and the Focus filter are not touched.
enum NotificationGrouping {
    struct Placement: Equatable {
        let thread: String
        let relevance: Double
    }

    static let dose = 1.0
    /// Also the score of an event this table does not name, so an alert about
    /// safety or the account never sinks below a nudge.
    static let measurement = 0.6
    static let mood = 0.4
    static let supply = 0.3
    static let hint = 0.1

    /// `thread` is the one the sender already set; it stays, except for a dose.
    static func placement(eventType: String?, category: String?, medicationId: String?, thread: String = "") -> Placement {
        let event = [eventType, category].compactMap(\.self).first { !$0.isEmpty }
        let medicationThread = medicationId.flatMap { $0.isEmpty ? nil : $0 }
            .map(MedicationIntakeRecordedPush.threadIdentifier(medicationId:))
        switch event {
        case RelayTemplate.medicationReminder:
            return Placement(thread: medicationThread ?? RelayTemplate.medicationReminder, relevance: dose)
        case MedicationIntakeRecordedPush.eventType:
            return Placement(thread: medicationThread ?? MedicationIntakeRecordedPush.eventType, relevance: hint)
        default:
            // A snoozed dose can come without its event; the medication says
            // what it is. A category of its own (the relay's secret one) does
            // not name a kind.
            if eventType == nil, let medicationThread { return Placement(thread: medicationThread, relevance: dose) }
            return Placement(thread: thread.isEmpty ? event ?? "" : thread, relevance: relevance(ofEvent: event))
        }
    }

    private static func relevance(ofEvent event: String?) -> Double {
        switch event {
        case "MOOD_REMINDER": mood
        case "MEDICATION_LOW_STOCK", RelayTemplate.syncStalled: supply
        case "DAILY_BRIEFING_NUDGE", "THRESHOLD_NUDGE", RelayTemplate.relayTest, RelayTemplate.emergencyWalletReady: hint
        default: measurement
        }
    }

    #if canImport(UserNotifications)
        /// Files `content` by what its `userInfo` and category say. Runs after
        /// both are set. `eventType` and `medicationId` are for a notice that
        /// carries neither.
        static func apply(to content: UNMutableNotificationContent, eventType: String? = nil, medicationId: String? = nil) {
            let placement = placement(
                eventType: eventType ?? content.userInfo["eventType"] as? String,
                category: content.categoryIdentifier,
                medicationId: medicationId ?? content.userInfo["medicationId"] as? String,
                thread: content.threadIdentifier
            )
            content.threadIdentifier = placement.thread
            content.relevanceScore = placement.relevance
        }
    #endif
}
