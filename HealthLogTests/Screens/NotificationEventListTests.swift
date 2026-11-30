import Foundation
@testable import HealthLog
import Testing

/// Settings > Notifications against the event list of server 1.49.0: every
/// row has a real name, the silent plumbing has no switch, and the rows stand
/// in topic order. Device test of 1.7.0 (319) showed eight rows titled
/// "Notification".
@Suite("Notification event list (server 1.49)")
struct NotificationEventListTests {
    /// `eventTypes` exactly as server 1.49.0 (beta-day) answers.
    static let server149 = [
        "MEDICATION_REMINDER", "MEASUREMENT_ANOMALY", "SYSTEM_ALERT", "MOOD_REMINDER", "CYCLE_PERIOD_SOON",
        "CYCLE_PERIOD_CONFIRM", "CYCLE_FERTILE_SOON", "COACH_NUDGE", "MEDICATION_LOW_STOCK", "MEASUREMENT_REMINDER",
        "MEDICATION_INTAKE_SYNC", "MEDICATION_INTAKE_RECORDED", "SECURITY_ALERT", "DAILY_BRIEFING",
        "SHARED_RECORD_INTAKE", "SEIZURE_CLUSTER"
    ]

    @Test("every listed event has its own title, the internal signals none")
    func everyRowNamed() {
        let listed = NotificationEventLocalization.listed(Self.server149)
        #expect(!listed.contains("MEDICATION_INTAKE_SYNC"))
        #expect(!listed.contains("MEDICATION_INTAKE_RECORDED"))
        #expect(listed.count == Self.server149.count - 2)
        let generic = String(localized: "Notification")
        for event in listed {
            let title = NotificationEventLocalization.title(for: event)
            #expect(title != nil && title != generic && title != event, "\(event) has no real title")
        }
    }

    @Test("rows stand grouped: medications, measurements, cycle and diary, then security and system")
    func topicOrder() {
        #expect(NotificationEventLocalization.listed(Self.server149) == [
            "DAILY_BRIEFING", "MOOD_REMINDER",
            "MEDICATION_REMINDER", "MEDICATION_LOW_STOCK", "SHARED_RECORD_INTAKE",
            "MEASUREMENT_REMINDER",
            "CYCLE_PERIOD_SOON", "CYCLE_PERIOD_CONFIRM", "CYCLE_FERTILE_SOON", "SEIZURE_CLUSTER",
            "COACH_NUDGE", "MEASUREMENT_ANOMALY",
            "SECURITY_ALERT", "SYSTEM_ALERT"
        ])
    }

    @Test("the new titles resolve in every shipped language", arguments: ["de", "en", "nl", "ko", "es"])
    func titlesTranslated(language: String) throws {
        let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let keys = [
            "notifications.event.cyclePeriodSoon", "notifications.event.cycleFertileSoon",
            "notifications.event.medicationLowStock", "notifications.event.securityAlert",
            "notifications.event.sharedRecordIntake", "notifications.event.sharedRecordIntake.hint",
            "notifications.event.seizureCluster", "notifications.event.seizureCluster.hint"
        ]
        for key in keys {
            let value = bundle.localizedString(forKey: key, value: "MISSING", table: nil)
            #expect(value != "MISSING" && value != key, "\(language) lacks \(key)")
        }
    }

    @Test("a stored preference for a hidden event does not bring its row back")
    func storedRowForHiddenEventStaysHidden() {
        // Update path: an account that toggled MEDICATION_INTAKE_SYNC on an
        // older build keeps its stored row on the server; the list still
        // leaves the event out.
        let payload = NotificationPreferencesPayload(
            channels: [],
            preferences: [NotificationPreference(channelId: "c", eventType: "MEDICATION_INTAKE_SYNC", enabled: false)],
            eventTypes: ["MEDICATION_INTAKE_SYNC", "MEDICATION_REMINDER"]
        )
        #expect(NotificationEventLocalization.listed(payload.eventTypes) == ["MEDICATION_REMINDER"])
    }
}
