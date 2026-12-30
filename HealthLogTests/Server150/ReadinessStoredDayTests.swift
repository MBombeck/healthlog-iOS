// App-target symbols (`WellnessScorePresentation`, `TodayHeroActionRoute`,
// `TodayHeroCopy`) are not in the SPM library; the SPM test build skips it.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    // HealthLog#1560 (contracts in healthlog-ios-#203 and #198): a stale
    // readiness is the stored value of its `asOfDay` with every component
    // `value: null, weight: 0`; without a stored day it is `insufficient`
    // with `reason: not_fresh`. The quiet-source rail row rides
    // `sync.reconnect` with `daily.action.openSource` and names its source
    // in the href.

    @Suite("Server 1.50: readiness from its stored day, quiet source route")
    struct ReadinessStoredDayTests {
        private let decoder = JSONDecoder.hlDefault

        private static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
            return calendar
        }()

        private static let provenance = #"""
        "provenance":{"inputs":["RESTING_HEART_RATE","HEART_RATE_VARIABILITY","SLEEP"],
                      "source":"DAY","windowDays":28,"computedAt":"2026-11-26T06:00:00Z"}
        """#

        private func staleStoredDay() throws -> DerivedMetricDTO {
            try decoder.decode(DerivedMetricDTO.self, from: Data(#"""
            {"metric":"READINESS","status":"ok",
             "value":{"score":81,"band":"green",
                      "components":[{"key":"rhr","value":null,"weight":0},
                                    {"key":"hrv","value":null,"weight":0},
                                    {"key":"sleep","value":null,"weight":0},
                                    {"key":"respiratory","value":null,"weight":0},
                                    {"key":"mood","value":null,"weight":0}],
                      "asOfDay":"2026-11-24","fresh":false},
             "coverage":{"requiredInputs":5,"presentInputs":3,"historyDays":21,"missing":[]},
             "confidence":{"score":70,"band":"medium"},
             \#(Self.provenance),
             "reason":null}
            """#.utf8))
        }

        // MARK: - Stale readiness: the stored day, no breakdown

        @Test("a stored-day readiness shows no contributor rows: no 0 bars, no weights")
        func storedDayHasNoBreakdown() throws {
            let dto = try staleStoredDay()
            #expect(WellnessScorePresentation.isStale(dto))
            // Like the web (`composite-score-anatomy.tsx` filters a stale
            // readiness's null components): no rows, so the sheet's section
            // stays away rather than drawing five empty or zero rows.
            #expect(WellnessScorePresentation.rankedContributors(dto).isEmpty)
            // The ring stays the empty face; only the line names the number.
            #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
            #expect(WellnessScorePresentation.ringTone(dto) == .notToday)
            let line = WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar, language: .de)
            #expect(line?.contains("81") == true)
            #expect(line?.contains("24.11.") == true)
        }

        @Test("without a stored day (insufficient, not_fresh) the empty state shows, never Zuletzt")
        func notFreshIsEmptyState() throws {
            let dto = try decoder.decode(DerivedMetricDTO.self, from: Data(#"""
            {"metric":"READINESS","status":"insufficient","value":null,
             "coverage":{"requiredInputs":5,"presentInputs":2,"historyDays":21,"missing":["hrv"]},
             "confidence":null,
             \#(Self.provenance),
             "reason":"not_fresh"}
            """#.utf8))
            #expect(dto.reason == "not_fresh")
            #expect(WellnessScorePresentation.isInsufficient(dto))
            #expect(!WellnessScorePresentation.isStale(dto))
            #expect(WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar, language: .de) == nil)
            #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
            #expect(WellnessScorePresentation.ringTone(dto) == .empty)
            #expect(WellnessScorePresentation.rankedContributors(dto).isEmpty)
        }

        // MARK: - Quiet source: sync.reconnect led by the href

        @Test("sync.reconnect goes to the source its href names, else the list")
        func reconnectFollowsHref() {
            typealias Route = TodayHeroActionRoute
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations#oura") == .integration(.oura))
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations#apple-health")
                == .appleHealthSettings)
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations#garmin") == .integration(.garmin))
            // A source without a page of its own, no fragment, or no href: the list.
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations#fitbit") == .integrations)
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations") == .integrations)
            #expect(Route.resolve(intent: "sync.reconnect", href: "/settings/integrations#") == .integrations)
            #expect(Route.resolve(intent: "sync.reconnect", href: nil) == .integrations)
            // `sync.open` (servers before #1560) keeps its route.
            #expect(Route.resolve(intent: "sync.open", href: "/settings/integrations#oura") == .integration(.oura))
        }

        @Test("the two sync_issue rows differ by status and label key, not by intent")
        func syncIssueRowsDecode() throws {
            let digest = try JSONDecoder().decode(DailyDigest.self, from: Data(#"""
            {
              "generatedAt": "2026-11-26T07:00:00Z",
              "phase": "final",
              "sleepPending": false,
              "score": { "value": 70, "band": "green", "delta": null },
              "topSignal": null,
              "briefingLead": "All steady.",
              "line": "All steady.",
              "worthALook": [
                { "kind": "sync_issue", "title": "Withings needs a reconnect", "status": "warning",
                  "actions": [{ "labelKey": "daily.action.reconnect", "intent": "sync.reconnect",
                                "href": "/settings/integrations" }] },
                { "kind": "sync_issue", "title": "Oura has been quiet", "status": "info",
                  "actions": [{ "labelKey": "daily.action.openSource", "intent": "sync.reconnect",
                                "href": "/settings/integrations#oura" }] }
              ]
            }
            """#.utf8))
            #expect(digest.worthALook.count == 2)
            let broken = digest.worthALook[0]
            let quiet = digest.worthALook[1]
            #expect(broken.actions.first?.intent == quiet.actions.first?.intent)
            #expect(broken.status == "warning")
            #expect(quiet.status == "info")
            let brokenAction = try #require(broken.actions.first)
            let quietAction = try #require(quiet.actions.first)
            #expect(TodayHeroActionRoute.resolve(intent: brokenAction.intent, href: brokenAction.href) == .integrations)
            #expect(TodayHeroActionRoute.resolve(intent: quietAction.intent, href: quietAction.href) == .integration(.oura))
            // The label key keeps its own word in the catalogue, never the fallback.
            let label = TodayHeroCopy.actionLabel(quietAction.labelKey)
            #expect(label != quietAction.labelKey)
            #expect(label != TodayHeroCopy.actionLabel(TodayHeroCopy.fallbackActionKey))
            #expect(label != TodayHeroCopy.actionLabel(brokenAction.labelKey))
        }
    }

#endif
