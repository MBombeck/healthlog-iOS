// App-target symbols (APIClient, stores, the Home views) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    // swiftlint:disable force_unwrapping
    /// The wire fixtures of the Home D suites (server 1.50, #203, server
    /// PR #1622): one ask of every kind, the admin rows, a digest and a morning
    /// with its two scores.
    enum HomeDFixtures {
        /// One ask of every tier, in the order the policy ranks them, with
        /// the actions `asks.ts` gives each kind.
        nonisolated static let asksJSON = #"""
        [
          { "kind": "dose_window", "tier": "safety", "itemKey": "dose_window:med-1:2026-11-27T07:00:00.000Z",
            "title": "Lisinopril is overdue", "body": "5 mg, planned for 08:00.", "subject": "Lisinopril",
            "actions": [
              { "labelKey": "daily.action.logDose", "intent": "dose.log", "href": "/medications/med-1" },
              { "labelKey": "daily.action.later", "intent": "dose.snooze:med-1" } ],
            "learnMore": null },
          { "kind": "coach_checkin", "tier": "decision", "itemKey": "coach_checkin:plan-7",
            "title": "How is the evening walk going?", "body": "Your plan is due for a look.", "subject": null,
            "actions": [
              { "labelKey": "daily.action.answer", "intent": "coach.checkin.adjust", "href": "/coach?ask=plan-7" },
              { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-27:coach_checkin:plan-7" } ],
            "learnMore": null },
          { "kind": "preventive_care", "tier": "due", "itemKey": "preventive_care:waist",
            "title": "Check-up due", "body": "Your waist measurement has been due for two weeks.", "subject": null,
            "actions": [
              { "labelKey": "daily.action.open", "intent": "checkup.view", "href": "/checkups" },
              { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-27:preventive_care:waist" } ],
            "learnMore": null },
          { "kind": "upcoming_visit", "tier": "due", "itemKey": "upcoming_visit:v-9",
            "title": "Visit tomorrow", "body": "Dr. Weber, 09:30.", "subject": null,
            "actions": [
              { "labelKey": "daily.action.open", "intent": "checkup.view", "href": "/checkups?visit=v-9" },
              { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-27:upcoming_visit:v-9" } ],
            "learnMore": null },
          { "kind": "sync_issue", "tier": "due", "itemKey": "sync_issue:withings",
            "title": "Reconnect Withings", "body": "Nothing has arrived since yesterday.", "subject": null,
            "actions": [
              { "labelKey": "daily.action.reconnectShort", "intent": "sync.reconnect", "href": "/settings/integrations#withings" },
              { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-27:sync_issue:withings" } ],
            "learnMore": null }
        ]
        """#

        /// The admin rows. The server sends them to a browser session only;
        /// the app still knows what each action means.
        nonisolated static let adminAsksJSON = #"""
        [
          { "kind": "push_relay", "tier": "decision", "itemKey": "push_relay:question",
            "title": "Send reminders to the iPhone?", "body": "Through the HealthLog relay.", "subject": null,
            "actions": [
              { "labelKey": "admin.pushRelay.question.yes", "intent": "relay.yes" },
              { "labelKey": "admin.pushRelay.question.no", "intent": "relay.no" } ],
            "learnMore": { "labelKey": "daily.action.learnMore", "href": "https://docs.healthlog.dev/push-relay" } },
          { "kind": "server_setup", "tier": "decision", "itemKey": "server_setup:notice",
            "title": "Finish the server setup", "body": "Two steps are open.", "subject": null,
            "actions": [
              { "labelKey": "daily.action.setUp", "intent": "admin.setup.open", "href": "/onboarding/server" },
              { "labelKey": "daily.action.later", "intent": "admin.notice.later" } ],
            "learnMore": null }
        ]
        """#

        nonisolated static func digestJSON(asks: String?) -> String {
            let field = asks.map { #", "asks": \#($0)"# } ?? ""
            return #"""
            { "generatedAt": "2026-11-27T07:00:00.000Z", "phase": "final", "sleepPending": false,
              "score": { "value": 78, "band": "green", "delta": 1, "numberBand": "green" },
              "topSignal": null, "briefingLead": null, "line": "A calm day.",
              "worthALook": [
                { "kind": "milestone", "itemKey": "milestone:steps", "title": "10,000 steps", "body": null,
                  "status": "success", "actions": [], "moduleKey": null } ]\#(field) }
            """#
        }

        nonisolated static let morningJSON = #"""
        {
          "lead": { "rank": 8, "key": "in_range", "text": "Everything is in range.", "language": "en" },
          "cards": [],
          "scores": {
            "sleep": { "ring": { "score": 64, "band": "yellow", "fresh": true, "asOfDay": "2026-11-27" },
                       "line": "6 h 05 min asleep", "href": "/insights/scores/sleep" },
            "readiness": { "ring": { "score": null, "band": null, "fresh": false, "asOfDay": "2026-11-24" },
                           "line": "Last 81 on Nov 24", "href": "/insights/scores/readiness" }
          },
          "generatedAt": "2026-11-27T07:00:00.000Z"
        }
        """#

        static func digest(asks: String?) throws -> DailyDigest {
            try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(digestJSON(asks: asks).utf8))
        }

        static func morning(_ json: String = morningJSON) throws -> DailyMorning {
            try JSONDecoder.hlDefault.decode(DailyMorning.self, from: Data(json.utf8))
        }

        static func asks(_ json: String) throws -> [DailyAsk] {
            try JSONDecoder.hlDefault.decode([DailyAsk].self, from: Data(json.utf8))
        }
    }

    // swiftlint:enable force_unwrapping

#endif
