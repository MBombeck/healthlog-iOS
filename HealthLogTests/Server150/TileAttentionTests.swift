// App-target symbols aren't in the SPM library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **Server 1.50: a tile outside its range speaks on Home's row.** The
    /// server orders the row (`tiles.order`: pinned, then `range`, `change`,
    /// `today`, then the rest), names why a tile moved forward
    /// (`tiles.attention`) and judges the two means of the comparison line
    /// (`tiles.comparison`, key `dashboard.tile-comparison-bands`). The app
    /// and words the deviation (`line`). The app takes all of it as it
    /// comes: the band as colour, the line word for word.
    @MainActor
    @Suite("Tile attention on Home (server 1.50)")
    struct TileAttentionTests {
        typealias Deviation = DashboardTileDeviation
        typealias Verdict = DashboardTileComparison.Verdict

        nonisolated static let snapshotJSON = #"""
        {"briefingState":"ready",
         "tiles":{"order":["steps","bp","weight","pulse","sleep"],
           "attention":{"bp":"range","weight":"range","pulse":"change","steps":"today"},
           "comparison":{
             "bp":{"avg7":{"band":"fair","side":"above"},"avg30":{"band":"good","side":null},
                   "line":"Über dem Zielbereich"},
             "weight":{"avg7":{"band":"good","side":null},"avg30":{"band":"low","side":"below"},
                       "line":"Unter dem Zielbereich"},
             "pulse":{"avg7":{"band":"low","side":"above"},"avg30":{"band":"purple","side":"sideways"},
                      "line":null},
             "steps":{"avg7":{"band":null,"side":null}},
             "sleep":"unreadable"}}}
        """#

        static func snapshot(_ json: String = snapshotJSON) throws -> DashboardSnapshotBriefing {
            try JSONDecoder().decode(DashboardSnapshotBriefing.self, from: Data(json.utf8))
        }

        // MARK: - Wire

        @Test("tiles.comparison decodes per widget; unknown tokens, null and an unreadable entry fall away alone")
        func comparisonDecodes() throws {
            let comparison = try Self.snapshot().tileComparison
            #expect(comparison["bp"] == .init(
                avg7: .init(band: .fair, side: .above), avg30: .init(band: .good), line: "Über dem Zielbereich"
            ))
            #expect(comparison["weight"]?.avg30 == .init(band: .low, side: .below))
            #expect(comparison["pulse"]?.avg30 == .init())
            #expect(comparison["pulse"]?.line == nil)
            #expect(comparison["steps"] == .init(avg7: .init(), avg30: nil))
            #expect(comparison["sleep"] == nil)
        }

        @Test("the field missing: no comparison, and the cached form carries none")
        func comparisonMissing() throws {
            let old = try Self.snapshot(#"{"briefingState":"ready","tiles":{"order":["bp"]}}"#)
            #expect(old.tileComparison.isEmpty)
            let raw = try #require(String(bytes: JSONEncoder().encode(old), encoding: .utf8))
            #expect(!raw.contains("comparison"))
            #expect(Deviation.resolve(kind: .bloodPressure, snapshot: old, isOpen: true) == .none)
            #expect(Deviation.resolve(kind: .bloodPressure, snapshot: nil, isOpen: true) == .none)
        }

        @Test("the comparison survives the snapshot's cached form")
        func comparisonRoundTrip() throws {
            let snapshot = try Self.snapshot()
            let again = try JSONDecoder().decode(
                DashboardSnapshotBriefing.self, from: JSONEncoder().encode(snapshot)
            )
            #expect(again.tileComparison == snapshot.tileComparison)
        }

        @Test(
            "every band with every side decodes as sent",
            arguments: [DashboardTileComparison.Band?.none] + DashboardTileComparison.Band.allCases.map(Optional.some),
            [DashboardTileComparison.Side?.none] + DashboardTileComparison.Side.allCases.map(Optional.some)
        )
        func everyCombination(band: DashboardTileComparison.Band?, side: DashboardTileComparison.Side?) throws {
            let token = { (value: String?) in value.map { "\"\($0)\"" } ?? "null" }
            let json = """
            {"briefingState":"ready","tiles":{"order":["bp"],"attention":{"bp":"range"},
             "comparison":{"bp":{"avg7":{"band":\(token(band?.rawValue)),"side":\(token(side?.rawValue))}}}}}
            """
            let snapshot = try Self.snapshot(json)
            let verdict = Verdict(band: band, side: side)
            #expect(snapshot.tileComparison["bp"]?.avg7 == verdict)
            let deviation = Deviation.resolve(kind: .bloodPressure, snapshot: snapshot, isOpen: true)
            #expect(deviation.avg7 == verdict)
            // The band colours the mean; the app words nothing from the side.
            #expect(deviation.line == nil)
            #expect(deviation.lineBand == band)
        }

        @Test("the band is the score rings' token")
        func tokens() {
            #expect(DashboardTileComparison.Band.good.token == HLScoreBandPalette.good)
            #expect(DashboardTileComparison.Band.fair.token == HLScoreBandPalette.fair)
            #expect(DashboardTileComparison.Band.low.token == HLScoreBandPalette.low)
        }

        // MARK: - The line

        @Test("the line stands as the server sent it, word for word")
        func lineAsDelivered() throws {
            let snapshot = try Self.snapshot()
            let bp = Deviation.resolve(kind: .bloodPressure, snapshot: snapshot, isOpen: true)
            #expect(bp.line == "Über dem Zielbereich")
            let weight = Deviation.resolve(kind: .weight, snapshot: snapshot, isOpen: true)
            #expect(weight.line == "Unter dem Zielbereich")
            // The app does not gate the line a second time: it follows the
            // field alone, whatever the attention map says.
            let json = Self.snapshotJSON.replacingOccurrences(of: #""bp":"range","#, with: "")
            let unranked = try Deviation.resolve(kind: .bloodPressure, snapshot: Self.snapshot(json), isOpen: true)
            #expect(unranked.line == "Über dem Zielbereich")
        }

        @Test("null, a missing field and an empty string give no line; the means keep their bands")
        func noLine() throws {
            let snapshot = try Self.snapshot()
            let resting = Deviation.resolve(kind: .restingHeartRate, snapshot: snapshot, isOpen: true)
            #expect(resting.line == nil)
            #expect(resting.avg7 == .init(band: .low, side: .above))
            #expect(Deviation.resolve(kind: .steps, snapshot: snapshot, isOpen: true).line == nil)
            let empty = try Self.snapshot(
                #"{"briefingState":"ready","tiles":{"comparison":{"bp":{"avg7":{"band":"fair","side":"above"},"line":""}}}}"#
            )
            #expect(Deviation.resolve(kind: .bloodPressure, snapshot: empty, isOpen: true).line == nil)
        }

        @Test("the line takes the band of the mean whose side it names: the week's, else the month's")
        func lineBand() {
            let week = Deviation(avg7: .init(band: .fair, side: .above), avg30: .init(band: .low, side: .above), line: "x")
            #expect(week.lineBand == .fair)
            let month = Deviation(avg7: .init(band: .good), avg30: .init(band: .low, side: .below), line: "x")
            #expect(month.lineBand == .low)
            // Unclear (no side anywhere): the week's band, else the month's.
            #expect(Deviation(avg7: .init(band: .good), avg30: .init(band: .fair), line: "x").lineBand == .good)
            #expect(Deviation(avg7: .init(), avg30: .init(band: .fair), line: "x").lineBand == .fair)
            // The named mean has no band: text colour.
            #expect(Deviation(avg7: .init(side: .above), avg30: .init(band: .fair), line: "x").lineBand == nil)
            #expect(Deviation(line: "x").lineBand == nil)
        }

        // MARK: - Key

        @Test("the key is known to the app and stored like the others")
        func keyIsKnown() {
            #expect(ServerFeatureKey(rawValue: "dashboard.tile-comparison-bands") == .dashboardTileComparisonBands)
            #expect(ServerFeatureKeys.isOpen(.dashboardTileComparisonBands, in: "daily.asks\ndashboard.tile-comparison-bands"))
            #expect(!ServerFeatureKeys.isOpen(.dashboardTileComparisonBands, in: "daily.asks"))
        }

        @Test("without the key nothing is coloured and no line stands, whatever the snapshot carries")
        func withoutKey() throws {
            let snapshot = try Self.snapshot()
            for kind in [MetricKind.bloodPressure, .weight, .restingHeartRate, .steps] {
                #expect(Deviation.resolve(kind: kind, snapshot: snapshot, isOpen: false) == .none)
            }
        }

        // MARK: - Attention by kind

        @Test("attention decodes per kind; the app draws nothing from it, it only arrives ordered")
        func attentionByKind() throws {
            let snapshot = try Self.snapshot()
            #expect(snapshot.tileAttention == ["bp": .range, "weight": .range, "pulse": .change, "steps": .today])
            let stripped = Self.snapshotJSON.replacingOccurrences(of: #""comparison":{"#, with: #""other":{"#)
            let without = try Self.snapshot(stripped)
            for kind in [MetricKind.bloodPressure, .weight, .restingHeartRate, .steps] {
                #expect(Deviation.resolve(kind: kind, snapshot: without, isOpen: true) == .none)
            }
        }

        // MARK: - Order as delivered

        @Test("the row stands in the order of tiles.order, whatever the attention map says")
        func orderAsDelivered() throws {
            let snapshot = try Self.snapshot()
            let saved = ["weight", "bp", "pulse", "sleep", "steps"]
            let shown = DashboardTileRow.ordered(saved, widgetId: { $0 }, serverOrder: snapshot.tileOrder)
            // The fixture's order deliberately differs from range, change,
            // today: the app does not sort by attention itself.
            #expect(shown == ["steps", "bp", "weight", "pulse", "sleep"])
        }

        @Test("a tile pinned on this device still goes first, then the server's order")
        func pinnedFirst() throws {
            let snapshot = try Self.snapshot()
            let shown = DashboardTileRow.ordered(
                ["weight", "bp", "pulse", "sleep", "steps"], widgetId: { $0 },
                serverOrder: snapshot.tileOrder, pinnedIds: ["sleep"]
            )
            #expect(shown == ["sleep", "steps", "bp", "weight", "pulse"])
        }

        @Test("without tiles.order the saved order stays")
        func olderServerOrder() {
            let saved = ["weight", "bp", "pulse"]
            #expect(DashboardTileRow.ordered(saved, widgetId: { $0 }, serverOrder: nil) == saved)
        }

        // MARK: - Guard

        /// The tile files draw the server's verdict. A range limit or the
        /// snapshot's `targetBands` in one of them means the app has started
        /// to place values itself again.
        @Test("no tile file compares a value with a range limit")
        func noBandMathInTileFiles() throws {
            let root = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let files = [
                "HealthLog/Screens/Dashboard/Tiles/DashboardTileDeviation.swift",
                "HealthLog/Screens/Dashboard/Tiles/DashboardTileRouter.swift",
                "HealthLog/Screens/Dashboard/Tiles/HLDashboardTile.swift",
                "HealthLog/Screens/Dashboard/Tiles/HLDashboardTile+SecondaryStats.swift",
                "HealthLog/Models/DashboardTileComparison.swift"
            ]
            let forbidden = ["greenMin", "greenMax", "orangeMin", "orangeMax", "targetBands", "TargetRanges"]
            for file in files {
                let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
                for word in forbidden {
                    #expect(!text.contains(word), "\(file) mentions \(word)")
                }
            }
            let deviation = try String(contentsOf: root.appendingPathComponent(files[0]), encoding: .utf8)
            for comparison in [" > ", " < ", " >= ", " <= "] {
                #expect(!deviation.contains(comparison), "DashboardTileDeviation compares with\(comparison)")
            }
            // The wording is the server's: no tile file words the deviation.
            for file in files {
                let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
                #expect(!text.contains("tile.deviation"), "\(file) words the deviation itself")
            }
        }

        // MARK: - An ask of a kind this build does not know

        @Test("an unknown ask kind draws without a symbol and its actions run the known routes")
        func unknownAskKind() throws {
            let asks = try HomeDFixtures.digest(asks: #"""
            [ { "kind": "sync_stalled", "tier": "due", "itemKey": "sync_stalled:oura",
                "title": "Oura has gone quiet", "body": "No data for three days.", "subject": "Oura",
                "actions": [
                  { "labelKey": "daily.action.reconnect", "intent": "sync.reconnect",
                    "href": "/settings/integrations#apple-health" },
                  { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-28:sync_stalled:oura" },
                  { "labelKey": "daily.action.brandNew", "intent": "sync.somethingNew" } ],
                "learnMore": null } ]
            """#).asks
            let ask = try #require(asks.first)
            #expect(ask.kind == "sync_stalled")
            #expect(ask.kindToken == nil)
            #expect(ask.title == "Oura has gone quiet")
            #expect(TodayAskRoute.resolve(ask.actions[0]) == .navigate(.appleHealthSettings))
            #expect(TodayAskRoute.resolve(ask.actions[1]) == .later(dismissKey: "ask-later:2026-11-28:sync_stalled:oura"))
            #expect(TodayAskRoute.laterAction(of: ask) != nil)
            // An intent nobody knows and no href: the button does nothing
            // rather than something wrong.
            #expect(TodayAskRoute.resolve(ask.actions[2]) == .none)
            // Every button has words, whatever the label key.
            #expect(ask.actions.allSatisfy { !TodayAsksPresentation.label($0).isEmpty })
        }
    }

#endif
