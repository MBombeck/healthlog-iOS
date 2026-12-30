// Hosts the real Insights tab in the test scene; the SPM library build has no
// app scene and no hermetic fixtures.
#if !SWIFT_PACKAGE && canImport(UIKit) && DEBUG

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **What Insights asks the server for, per screen event (#204).**
    ///
    /// The real ``InsightsContainerScreen`` on the ``ScreenBudgetRig``. The
    /// test walks the events a person produces (open the tab, page to a
    /// metric, page back, leave the tab and return, push a sub page and pop,
    /// send the app to the background and bring it back) and counts the
    /// requests each one costs.
    ///
    /// The contract: opening and a first visit cost a bounded number of
    /// requests, and coming back to something that was just loaded costs
    /// none. The numbers are printed (`INSIGHTS-BUDGET`), so a regression
    /// names the route that came back.
    @MainActor
    @Suite("Insights request budget per screen event", .serialized, .mockURLSession)
    struct InsightsRequestBudgetTests {
        /// The most one landing on a metric may ask for. It builds the page
        /// and its two neighbours, each with its series, its list, its range
        /// comparison and its usual-range line (14 measured on blood
        /// pressure, #204; the targets are read once per opening, not
        /// once per page).
        static let firstVisitBudget = 14
        /// The most the first opening of the tab may ask for, cold: 28 reads
        /// of the screen (since #303 the medications store also reads the
        /// reminder thresholds once), and the container's reachability probe
        /// (`/api/health`) when it lands inside the window.
        static let openBudget = 29

        @Test("opening, paging, returning and foregrounding stay inside their request budgets")
        func requestBudgetPerEvent() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let router = rig.container.appRouter
            let stage = rig.stage

            let open = try await rig.measureOpen()
            #expect(
                open.requests.contains { $0.hasPrefix("GET /api/insights/comprehensive") },
                "the overview never loaded: the harness did not reach the server"
            )
            let metrics: [MetricKind] = [.bloodPressure, .pulse, .sleep, .weight]
            var firstVisits: [MetricKind: ScreenEventCost] = [:]
            for kind in metrics {
                firstVisits[kind] = try await rig.measure("first visit \(kind.rawValue)") {
                    router.selectInsightsMetric(kind)
                }
            }
            let backToOverview = try await rig.measure("back to overview") { router.requestInsightsRoot() }
            let revisit = try await rig.measure("revisit bloodPressure") { router.selectInsightsMetric(.bloodPressure) }
            _ = try await rig.measure("leave the tab") { stage.tab = 1 }
            let tabReturn = try await rig.measure("return to the tab") { stage.tab = 0 }
            _ = try await rig.measure("push timeline") { router.insightsPath.append(InsightsRoute.timeline) }
            let pop = try await rig.measure("pop timeline") { router.insightsPath.removeLast() }
            _ = try await rig.measure("background") { stage.phase = .background }
            let foreground = try await rig.measure("foreground") { stage.phase = .active }
            rig.printReport("INSIGHTS-BUDGET")

            // Opening: bounded, and no route more than once. #204: the
            // summaries slice has two readers (availability, and the recovery
            // family with its own decoder and cache row); they share one
            // request now.
            #expect(open.requests.count <= Self.openBudget, "opening Insights asked \(open.requests.count) times")
            #expect(open.repeated.isEmpty, "opening Insights asked twice for \(open.repeated)")
            // The year of the mood relations is the answer without `?days`.
            #expect(
                !open.requests.contains { $0.contains("/api/mood/insights?days=365") },
                "opening Insights asked for the mood year on its own"
            )
            // A first visit: bounded, no route twice.
            for kind in metrics {
                let cost = try #require(firstVisits[kind])
                #expect(cost.requests.count <= Self.firstVisitBudget, "\(kind) asked \(cost.requests.count) times")
                #expect(cost.repeated.isEmpty, "\(kind) asked twice for \(cost.repeated)")
            }
            // #204: the targets are one row for every page; a page that
            // reads them again is a reader without the shared cache.
            let targetReads = ([open] + Array(firstVisits.values)).flatMap(\.requests)
                .count { $0 == "GET /api/insights/targets" }
            #expect(targetReads <= 1, "the targets were read \(targetReads) times over the opening and four pages")
            #expect(
                firstVisits.values.contains { $0.requests.contains { $0.contains("/api/measurements/series") } },
                "no metric page loaded its series: the pager was not reached"
            )
            // Coming back to what was just loaded costs nothing.
            #expect(backToOverview.requests.isEmpty, "back to the overview reloaded \(backToOverview.grouped)")
            #expect(revisit.requests.isEmpty, "a visited page reloaded \(revisit.grouped)")
            #expect(tabReturn.requests.isEmpty, "returning to the tab reloaded \(tabReturn.grouped)")
            #expect(pop.requests.isEmpty, "popping a sub page reloaded \(pop.grouped)")
            #expect(foreground.requests.isEmpty, "a short background reloaded \(foreground.grouped)")
        }

        /// The same walk against a server with every capability this build
        /// knows. The walk above plays a 1.49 server, where the chart marks,
        /// the series batch and the day curves are off, so three reads of
        /// `/api/insights/context` within a quarter of a second (production,
        /// 23.12.2026) never showed in it.
        @Test("against a server with all current features no event asks twice for the same")
        func currentServerAsksNothingTwice() async throws {
            let rig = try await ScreenBudgetRig(
                features: ServerFeatureKey.allCases.map(\.rawValue),
                rewrite: Self.answeringChartContext
            ) { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let router = rig.container.appRouter
            let stage = rig.stage

            var events = try await [("open", rig.measureOpen())]
            for kind in [MetricKind.bloodPressure, .weight, .sleep] {
                let cost = try await rig.measure("first visit \(kind.rawValue)") { router.selectInsightsMetric(kind) }
                events.append((kind.rawValue, cost))
            }
            _ = try await rig.measure("leave the tab") { stage.tab = 1 }
            let tabReturn = try await rig.measure("return to the tab") { stage.tab = 0 }
            rig.printReport("INSIGHTS-BUDGET current server")

            for (name, cost) in events {
                #expect(cost.repeated.isEmpty, "\(name) asked twice for \(cost.repeated)")
            }
            #expect(
                events.contains { $0.1.requests.contains("GET /api/insights/context") },
                "no page asked for its marks: the features did not reach the screen"
            )
            #expect(tabReturn.requests.isEmpty, "returning to the tab reloaded \(tabReturn.grouped)")
        }

        /// #204: a look of a third of a second used to throw every
        /// request away, and the way back sent them all again.
        @Test("a short look finishes loading; the way back asks for nothing it already asked for")
        func shortLookIsNotThrownAway() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let stage = rig.stage
            try await Task.sleep(for: .milliseconds(300))
            stage.tab = 1
            let look = try await rig.measureOpen("short look")
            let back = try await rig.measure("way back") { stage.tab = 0 }
            rig.printReport("INSIGHTS-BUDGET short look")
            #expect(look.requests.contains { $0.hasPrefix("GET /api/insights/comprehensive") })
            let again = Set(look.requests).intersection(back.requests)
            #expect(again.isEmpty, "asked again on the way back: \(again.sorted())")
        }

        /// The fixtures know no chart context; their catch-all is no object.
        nonisolated static let answeringChartContext: @Sendable (String, Data) -> Data = { path, body in
            guard path == ChartContextRepository.path else { return body }
            return Data(#"{"data":{"today":"2026-12-23","medications":[],"illnesses":[],"cyclePhases":[]},"error":null}"#.utf8)
        }

        /// #203 (server 1.50): the snapshot carries the score's pillars,
        /// so the whole `/api/analytics` answer is no longer read for them.
        @Test("a snapshot with pillars costs no /api/analytics read; without them the read stays")
        func snapshotPillarsReplaceTheAnalyticsRead() async throws {
            func analyticsReads(pillars: Bool) async throws -> Int {
                let rig = try await ScreenBudgetRig(rewrite: pillars ? Self.addingPillars : nil) { InsightsContainerScreen() }
                defer { rig.tearDown() }
                // The score's head reads the pillars and then the course's
                // history, in one task: once the history was asked for, the
                // pillar read has either gone out or been left out.
                let open = try await rig.measureOpen {
                    $0.container.healthScoreStore.score != nil && $0.asked("GET /api/insights/score-history")
                }
                rig.printReport("INSIGHTS-BUDGET pillars \(pillars)")
                #expect(rig.container.healthScoreStore.score != nil, "the score never loaded")
                return open.requests.count { $0 == "GET /api/analytics" }
            }
            #expect(try await analyticsReads(pillars: false) == 1, "a 1.49 server reads the pillars from /api/analytics")
            #expect(try await analyticsReads(pillars: true) == 0)
        }

        /// The snapshot fixture as server 1.50 sends it.
        nonisolated static let addingPillars: @Sendable (String, Data) -> Data = { path, body in
            guard path == "/api/dashboard/snapshot",
                  var root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return body }
            let rows: [[String: Any]] = [
                ["id": "BLOOD_PRESSURE", "label": "Blutdruck", "value": 82, "reason": NSNull(), "reasonCode": NSNull()],
                ["id": "ACTIVITY", "label": "Aktivität", "value": 64, "reason": NSNull(), "reasonCode": NSNull()],
                ["id": "SLEEP", "label": "Schlaf", "value": NSNull(), "reason": "Nicht erfasst", "reasonCode": "not_tracked"]
            ]
            func inject(_ object: inout [String: Any]) {
                guard var score = object["healthScore"] as? [String: Any] else { return }
                score["pillars"] = rows
                object["healthScore"] = score
            }
            if var data = root["data"] as? [String: Any] {
                inject(&data)
                root["data"] = data
            } else {
                inject(&root)
            }
            return (try? JSONSerialization.data(withJSONObject: root)) ?? body
        }

        @Test("a data change opens the loads again: the page is not frozen")
        func dataChangeReloads() async throws {
            let rig = try await ScreenBudgetRig { InsightsContainerScreen() }
            defer { rig.tearDown() }
            let stage = rig.stage
            _ = try await rig.measureOpen()
            _ = try await rig.measure("leave the tab") { stage.tab = 1 }
            await rig.container.swr.invalidate([.insightsComprehensive])
            let tabReturn = try await rig.measure("return after a change") { stage.tab = 0 }
            rig.printReport("INSIGHTS-BUDGET change")
            #expect(!tabReturn.requests.isEmpty, "after a data change nothing was read again on return")
            #expect(tabReturn.repeated.isEmpty, "the reload asked twice for \(tabReturn.repeated)")
        }
    }

#endif
