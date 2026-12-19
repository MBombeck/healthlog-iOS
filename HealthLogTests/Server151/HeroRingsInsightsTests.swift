// App-target symbols (the Insights views) aren't in the SPM library; skip
// under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Server 1.51 (#232): the Insights score cards of an account that
    /// never chose rings look as they did on 1.50.** Both servers resolve
    /// `selectedScoreRings` on read, so the app gets each version's default
    /// for such an account: `[MED_COMPLIANCE]` up to 1.50, `[SLEEP_SCORE,
    /// READINESS]` from 1.51. The selection only governs `RECOVERY_SCORE` at
    /// Insights, and neither default holds it, so the same cards show.
    @MainActor
    @Suite("Server 1.51: Insights cards of an untouched account")
    struct HeroRingsInsightsTests {
        /// `GET /api/dashboard/widgets` for an account that never chose, 1.50.
        nonisolated static let untouched150 = #"""
        {"version":1,"widgets":[],"selectedScoreRings":["MED_COMPLIANCE"],"heroRingOrder":["HEALTH_SCORE","MED_COMPLIANCE"]}
        """#

        /// The same account on 1.51.
        nonisolated static let untouched151 = #"""
        {"version":1,"widgets":[],"selectedScoreRings":["SLEEP_SCORE","READINESS"],"heroRingOrder":["HEALTH_SCORE","SLEEP_SCORE","READINESS"]}
        """#

        private static func layout(_ json: String) throws -> DashboardWidgetLayout {
            try JSONDecoder.hlDefault.decode(DashboardWidgetLayout.self, from: Data(json.utf8))
        }

        /// What the Insights views hand the resolver: the selection, or `nil`
        /// while the layout carries none (``InsightsScoreHead``).
        private static func selection(_ layout: DashboardWidgetLayout) -> [ScoreRingID]? {
            layout.hasExplicitScoreRingSelection ? layout.resolvedScoreRingSelection : nil
        }

        /// The visible cards: the head's optional scores and the grid.
        private static func cards(_ layout: DashboardWidgetLayout, hidden: Set<String> = []) -> [[String]] {
            let selection = selection(layout)
            return [
                InsightsScoreHead.optionalScores(selection: selection, hidden: hidden),
                InsightsScoreCardResolution.visibleOrderedIDs(
                    catalogue: InsightsScoreCardsBlock.hideableCardOrder,
                    selection: selection,
                    hidden: hidden
                )
            ]
        }

        @Test("an untouched account on 1.50: the server default governs recovery, which stays hidden")
        func untouchedOn150() throws {
            let layout = try Self.layout(Self.untouched150)
            #expect(layout.hasExplicitScoreRingSelection)
            #expect(Self.cards(layout)[0] == ["STRESS_SCORE", "STRAIN_SCORE"])
        }

        @Test("an untouched account on 1.51 sees the same cards as on 1.50")
        func untouchedOn151() throws {
            let old = try Self.layout(Self.untouched150)
            let new = try Self.layout(Self.untouched151)
            #expect(Self.cards(new) == Self.cards(old))
            #expect(Self.cards(new, hidden: ["STRESS_SCORE"]) == Self.cards(old, hidden: ["STRESS_SCORE"]))
            #expect(!Self.cards(new)[1].contains("RECOVERY_SCORE"))
        }

        @Test("update path: before the first read the hide list governs, a chosen recovery ring stays on 1.51")
        func updatePath() throws {
            // The layout the app holds before any read carries no selection.
            let empty = DashboardWidgetLayout(widgets: [])
            #expect(!empty.hasExplicitScoreRingSelection)
            #expect(Self.cards(empty)[0] == ["RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"])
            // Who chose recovery on 1.50 keeps it after the update: 1.51 keeps
            // the chosen ring in both fields.
            let chosen150 = try Self.layout(#"""
            {"version":1,"widgets":[],"selectedScoreRings":["RECOVERY_SCORE"],"heroRingOrder":["HEALTH_SCORE","RECOVERY_SCORE"]}
            """#)
            let chosen151 = try Self.layout(#"""
            {"version":1,"widgets":[],"selectedScoreRings":["RECOVERY_SCORE"],"heroRingOrder":["HEALTH_SCORE","RECOVERY_SCORE"]}
            """#)
            #expect(Self.cards(chosen151) == Self.cards(chosen150))
            #expect(Self.cards(chosen151)[0].first == "RECOVERY_SCORE")
            // A 1.51 choice the old picker cannot name (the cycle ring alone)
            // falls back to the 1.50 default: recovery stays hidden.
            let cycleOnly = try Self.layout(#"""
            {"version":1,"widgets":[],"selectedScoreRings":["CYCLE"],"heroRingOrder":["CYCLE"]}
            """#)
            #expect(try Self.cards(cycleOnly) == Self.cards(Self.layout(Self.untouched150)))
        }
    }

#endif
