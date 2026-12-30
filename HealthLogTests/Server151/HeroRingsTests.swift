// App-target symbols (the Home views, the stores) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// **Server 1.51 (#232): the rings of Home's score row.** Three by
    /// default, as many as the person picks (the cycle ring included), in
    /// their order, behind `dashboard.hero-rings`. Without the key the row
    /// and its picker stay as they were.
    @MainActor
    @Suite("Server 1.51: hero rings on Home")
    struct HeroRingsTests {
        private typealias Fx = HomeDFixtures

        /// A 1.51 morning: five rings shown in the person's order, the cycle
        /// and the dose ring among them.
        nonisolated static let morningJSON = #"""
        {
          "lead": { "rank": 8, "key": "in_range", "text": "Everything is in range.", "language": "en" },
          "cards": [],
          "scores": {
            "sleep": { "ring": { "score": 64, "band": "yellow", "fresh": true, "asOfDay": "2026-11-27" },
                       "line": "6 h 05 min asleep", "shortLabel": "Sleep", "href": "/insights/scores/sleep" },
            "readiness": { "ring": { "score": 71, "band": "green", "fresh": true, "asOfDay": "2026-11-27" },
                           "line": null, "shortLabel": "Readiness", "href": "/insights/scores/readiness" },
            "recovery": { "ring": { "score": 58, "band": null, "fresh": true, "asOfDay": "2026-11-27" },
                          "line": "WHOOP", "shortLabel": "Recovery", "href": "/insights/scores/recovery" },
            "medications": { "ring": { "score": 67, "band": "yellow", "fresh": true, "asOfDay": "2026-11-27" },
                             "line": "2/3", "shortLabel": "Medications", "href": "/medications" },
            "cycle": { "ring": { "score": 43, "band": null, "fresh": true, "asOfDay": "2026-11-27" },
                       "line": "Day 12", "shortLabel": "Cycle", "href": "/cycle",
                       "cycle": { "day": 12, "phase": "FOLLICULAR", "nextStart": "2026-12-14" } }
          },
          "heroRings": {
            "chosen": ["CYCLE", "HEALTH_SCORE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE", "SLEEP_SCORE"],
            "shown": ["CYCLE", "HEALTH_SCORE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE"],
            "choices": ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS", "RECOVERY_SCORE", "MED_COMPLIANCE", "CYCLE", "FUTURE_RING"]
          },
          "generatedAt": "2026-11-27T07:00:00.000Z"
        }
        """#

        private static func morning() throws -> DailyMorning {
            try Fx.morning(morningJSON)
        }

        // MARK: - Decode

        @Test("heroRings and the scores recovery, medications and cycle decode")
        func decodes() throws {
            let morning = try Self.morning()
            let rings = try #require(morning.heroRings)
            #expect(rings.shownRings == [.cycle, .healthScore, .medCompliance, .readiness, .recovery])
            #expect(rings.chosenRings.count == 6)
            // A ring a later server adds stays raw and is left out where named.
            #expect(rings.choices.contains("FUTURE_RING"))
            #expect(!rings.choiceRings.map(\.rawValue).contains("FUTURE_RING"))
            #expect(morning.scores?.recovery?.line == "WHOOP")
            #expect(morning.scores?.medications?.line == "2/3")
            let cycle = try #require(morning.scores?.cycle)
            #expect(cycle.cycle == DailyMorning.CycleFacts(day: 12, phase: "FOLLICULAR", nextStart: "2026-12-14"))
            #expect(cycle.ring.band == nil)
        }

        @Test("a 1.50 morning has no heroRings and no new scores; a malformed heroRings is dropped, not fatal")
        func olderMorningDecodes() throws {
            let old = try Fx.morning()
            #expect(old.heroRings == nil)
            #expect(old.scores?.recovery == nil)
            #expect(old.scores?.cycle == nil)
            let broken = try Fx.morning(Self.morningJSON.replacingOccurrences(
                of: #""shown": ["CYCLE""#, with: #""shownX": ["CYCLE""#
            ))
            #expect(broken.heroRings == nil)
            #expect(broken.scores?.sleep != nil)
            // A cycle tile without its facts has no day to show.
            let factless = try Fx.morning(Self.morningJSON.replacingOccurrences(
                of: #""cycle": { "day": 12"#, with: #""cycleX": { "day": 12"#
            ))
            #expect(factless.scores?.cycle == nil)
        }

        // MARK: - Limits

        @Test("with the key every offered ring may be chosen; without it three score rings plus the Health score")
        func limits() {
            let offered = HeroRingChoice.catalogue
            #expect(HeroRingChoice.maximum(heroRingsOpen: true, offered: offered) == 6)
            #expect(HeroRingChoice.maximum(heroRingsOpen: false, offered: offered) == 4)
            #expect(ScoreRingID.maxSelected == 3)
            var chosen = HeroRingChoice.defaultChosen
            for ring in offered {
                chosen = HeroRingChoice.toggling(ring, in: chosen, maximum: 6)
                if !chosen.contains(ring) { chosen = HeroRingChoice.toggling(ring, in: chosen, maximum: 6) }
            }
            #expect(Set(chosen) == Set(offered))
            // At the cap nothing is added; the last ring is never taken out.
            #expect(HeroRingChoice.toggling(.cycle, in: [.healthScore, .sleepScore], maximum: 2) == [.healthScore, .sleepScore])
            #expect(HeroRingChoice.toggling(.readiness, in: [.readiness], maximum: 6) == [.readiness])
        }

        @Test("the key is read from the stored feature list")
        func keyGate() {
            #expect(HeroRingChoice.isOpen(featureKeys: "daily.asks\ndashboard.hero-rings"))
            #expect(!HeroRingChoice.isOpen(featureKeys: "daily.asks"))
            #expect(!HeroRingChoice.isOpen(featureKeys: nil))
        }

        // MARK: - Default

        @Test("whoever never chose sees three rings or fewer")
        func defaultIsThree() {
            let none = HeroRingChoice.chosen(resolved: nil, storedOrder: nil)
            #expect(none == [.healthScore, .sleepScore, .readiness])
            #expect(HeroRingChoice.chosen(resolved: nil, storedOrder: []).count <= 3)
            // The untouched 1.50 default is filled to three, as the server does.
            let legacy = HeroRingChoice.chosen(resolved: nil, storedOrder: ["HEALTH_SCORE", "MED_COMPLIANCE"])
            #expect(legacy == [.healthScore, .medCompliance, .sleepScore])
            // Stored as the server stores it.
            let fields = HeroRingChoice.fields(none)
            #expect(fields.selected == ["SLEEP_SCORE", "READINESS"])
            #expect(fields.order == ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS"])
            #expect(HeroRingChoice.fields([]).order.count == 3)
        }

        // MARK: - Order

        @Test("the chosen order survives the save, the Health score only where chosen")
        func orderIsKept() throws {
            let layout = DashboardWidgetLayout(widgets: [], selectedScoreRings: ["READINESS"], heroRingOrder: ["HEALTH_SCORE", "READINESS"])
            let chosen: [HeroRingID] = [.cycle, .readiness, .medCompliance, .healthScore, .recovery]
            let next = layout.settingHeroRings(chosen)
            #expect(next.heroRingOrder == ["CYCLE", "READINESS", "MED_COMPLIANCE", "HEALTH_SCORE", "RECOVERY_SCORE"])
            #expect(next.selectedScoreRings == ["CYCLE", "READINESS", "MED_COMPLIANCE", "RECOVERY_SCORE"])
            let encoded = try JSONEncoder.hlDefault.encode(next.wireBody(sending: [.selectedScoreRings, .heroRingOrder]))
            let body = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            #expect(body["heroRingOrder"] as? [String] == ["CYCLE", "READINESS", "MED_COMPLIANCE", "HEALTH_SCORE", "RECOVERY_SCORE"])
            #expect((body["selectedScoreRings"] as? [String])?.count == 4)
            // Without the Health score it is left out of both fields.
            #expect(layout.settingHeroRings([.sleepScore]).heroRingOrder == ["SLEEP_SCORE"])
            // A later server's ring in the stored order is carried back at the end.
            let future = DashboardWidgetLayout(widgets: [], heroRingOrder: ["FUTURE_RING", "HEALTH_SCORE"])
            #expect(future.settingHeroRings([.readiness]).heroRingOrder == ["READINESS", "FUTURE_RING"])
            // Moving one place, unchanged at an end.
            #expect(HeroRingChoice.moving(.readiness, by: -1, in: [.healthScore, .readiness]) == [.readiness, .healthScore])
            #expect(HeroRingChoice.moving(.healthScore, by: -1, in: [.healthScore, .readiness]) == [.healthScore, .readiness])
            // The server's resolved choice pre-fills the picker as given.
            #expect(HeroRingChoice.chosen(resolved: [.cycle, .healthScore], storedOrder: ["HEALTH_SCORE"]) == [.cycle, .healthScore])
        }

        // MARK: - Cycle

        @Test("the cycle ring is offered only when the server offers it, and then it can be chosen")
        func cycleIsChoosable() throws {
            let offered = try HeroRingChoice.offered(choices: Self.morning().heroRings?.choiceRings, chosen: HeroRingChoice.defaultChosen)
            #expect(offered.contains(.cycle))
            let chosen = HeroRingChoice.toggling(.cycle, in: HeroRingChoice.defaultChosen, maximum: offered.count)
            #expect(chosen.last == .cycle)
            // Without the server's offer (no morning yet) no cycle ring.
            #expect(!HeroRingChoice.offered(choices: nil, chosen: HeroRingChoice.defaultChosen).contains(.cycle))
            // A chosen ring is always listed, so a choice never vanishes.
            #expect(HeroRingChoice.offered(choices: [.healthScore], chosen: [.healthScore, .recovery]) == [.healthScore, .recovery])
            #expect(HeroRingID.cycle.label == String(localized: "Cycle"))
        }

        // MARK: - The row

        @Test("with the key the row draws heroRings.shown in its order; the cycle shows its day, the doses their tally")
        func rowDrawsShown() throws {
            let tiles = try TodayScoreRowPresentation.tiles(
                digest: Fx.digest(asks: nil),
                morning: Self.morning(),
                heroRings: true
            )
            #expect(tiles.map(\.id) == [.cycle, .health, .medications, .readiness, .recovery])
            let cycle = tiles[0]
            #expect(cycle.value == "12")
            #expect(cycle.fraction == 0.43)
            #expect(!cycle.isStale)
            #expect(cycle.tone == .resolve(serverBand: nil, hasValue: true, isFromToday: true))
            #expect(cycle.spokenBase.contains("Day 12"))
            #expect(tiles[2].value == "2/3")
            #expect(tiles[4].value == "58")
        }

        @Test("the ring widgets get the row's rings in its order, then the chosen ones without a value (#379)")
        func ringWidgets() throws {
            let digest = try Fx.digest(asks: nil)
            let rings = try WidgetRingGlance.home(digest: digest, morning: Self.morning(), shortLabels: true, heroRings: true)
            #expect(rings.map(\.kindRaw) == [
                "CYCLE", "HEALTH_SCORE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE", "SLEEP_SCORE"
            ])
            #expect(rings.map(\.isOnHome) == [true, true, true, true, true, false])
            let doses = rings[2]
            #expect(doses.value == "2/3" && doses.bandRaw == "yellow" && doses.shortName == "Medications")
            #expect(rings[0].value == "12" && rings[0].spokenValue == "Day 12" && rings[0].bandRaw == nil)
            #expect(rings[4].line == "WHOOP" && rings[4].value == "58")
            #expect(try WidgetRingGlance.home(digest: digest, morning: Self.morning(), heroRings: false).isEmpty)
            #expect(try WidgetRingGlance.home(digest: digest, morning: Fx.morning(), heroRings: true).isEmpty)
        }

        @Test("the ring widgets keep the usual order: the time of day moves the rings of Home alone (#361)")
        func ringWidgetsIgnoreTheMorning() throws {
            let usual = #""HEALTH_SCORE", "SLEEP_SCORE", "READINESS""#
            let morning = try Fx.morning(Self.morningJSON
                .replacingOccurrences(
                    of: #""CYCLE", "HEALTH_SCORE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE", "SLEEP_SCORE""#, with: usual
                )
                .replacingOccurrences(
                    of: #""CYCLE", "HEALTH_SCORE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE""#, with: usual
                ))
            let digest = try Fx.digest(asks: nil)
            let tiles = TodayScoreRowPresentation.tiles(digest: digest, morning: morning, heroRings: true)
            var opening = TodayTimeOfDay.Opening()
            opening.drawn(lead: TodayTimeOfDay.lead(isMorning: true, fromToday: Set(tiles.map(\.id.ring))))
            #expect(opening.order(tiles, follows: true, ring: \.id.ring).map(\.id) == [.sleep, .readiness, .health])
            let seven = try #require(Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: .now))
            let rings = WidgetRingGlance.home(digest: digest, morning: morning, heroRings: true, now: seven)
            #expect(rings.prefix(3).map(\.kindRaw) == ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS"])
        }

        @Test("every ring's tile answers to that ring")
        func tileRingRoundTrip() {
            #expect(HeroRingID.allCases.allSatisfy { TodayScoreTile.Score($0).ring == $0 })
        }

        @Test("a ring's link opens that score, an unknown one goes nowhere (#379)")
        func ringLinks() throws {
            for kind in WidgetRingKind.allCases {
                let route = try DeepLinkRoute(url: #require(kind.link))
                switch kind {
                case .health, .sleep, .readiness, .recovery:
                    #expect(route == HeroRingID(rawValue: kind.rawValue).map(DeepLinkRoute.score))
                case .medications: #expect(route == .medications)
                case .cycle: #expect(route == .cycle)
                case .steps: #expect(route == .insights(metric: InsightsLayoutTileId.steps))
                }
            }
            let unknown = try #require(URL(string: "healthlog://score/NOPE"))
            #expect(DeepLinkRoute(url: unknown) == .unknown(unknown))
            #expect(try DeepLinkRoute(url: #require(WidgetOverviewPlan.captureLink)) == .capture)
            let router = AppRouter()
            router.apply(.score(.sleepScore), isAuthenticated: true)
            #expect(router.selectedTab == .home)
            #expect(router.consumePendingScore() == .sleepScore)
            #expect(router.consumePendingScore() == nil)
        }

        @Test("without the key (an older server) the row is the Health score, sleep and readiness, whatever the morning says")
        func updatePathWithoutKey() throws {
            let tiles = try TodayScoreRowPresentation.tiles(
                digest: Fx.digest(asks: nil),
                morning: Self.morning(),
                heroRings: false
            )
            #expect(tiles.map(\.id) == [.health, .sleep, .readiness])
            // With the key but a morning cached before the field: the row it had.
            let cached = try TodayScoreRowPresentation.tiles(digest: Fx.digest(asks: nil), morning: Fx.morning(), heroRings: true)
            #expect(cached.map(\.id) == [.health, .sleep, .readiness])
            // The capped picker stays capped and keeps the anchor first.
            let legacy = DashboardWidgetLayout(widgets: [])
                .settingScoreRings(selected: [.readiness, .sleepScore, .recovery, .medCompliance], heroOrder: [])
            #expect(legacy.selectedScoreRings == ["READINESS", "SLEEP_SCORE", "RECOVERY_SCORE"])
            #expect(legacy.heroRingOrder?.first == "HEALTH_SCORE")
            #expect(legacy.heroRingOrder?.contains("CYCLE") == false)
            #expect(legacy.heroRingOrder?.count == HeroRingID.maxOrderLength)
        }

        // MARK: - Layout from four rings

        @Test("up to three rings stand in one line at every width, as before")
        func threeStayInOneLine() {
            for width: CGFloat in [0, 256, 329, 408, 434, 508, 637, 712, 802, 1000, 1101, 1344] {
                for count in 1 ... 3 {
                    #expect(TodayScoreRowLayout.arrangement(count: count, rowWidth: width) == .fits)
                }
            }
        }

        @Test("from four rings a phone scrolls with three in view, never a second line")
        func phoneScrollsFromFour() {
            // Phone widths (the card's inner width at 320 to 440 pt windows).
            for width: CGFloat in [256, 329, 376] {
                for count in 4 ... 6 {
                    guard case let .scrolls(inView, tile) = TodayScoreRowLayout.arrangement(count: count, rowWidth: width) else {
                        Issue.record("\(count) rings at \(width) do not scroll")
                        continue
                    }
                    #expect(inView == 3)
                    // The rings keep the size they have with three, and each
                    // has at least its own width.
                    let diameter = TodayScoreRowLayout.scrollRingDiameter(rowWidth: width)
                    #expect(diameter == TodayScoreRowLayout.ringDiameter(rowWidth: width, count: 3))
                    #expect(tile >= diameter)
                }
            }
            #expect(TodayScoreRowLayout.scrollRingDiameter(rowWidth: 376) == TodayScoreRowLayout.sharedRingDiameter)
            // Not yet measured: it scrolls with three in view.
            if case let .scrolls(inView, _) = TodayScoreRowLayout.arrangement(count: 5, rowWidth: 0) {
                #expect(inView == 3)
            } else {
                Issue.record("an unmeasured row of five does not scroll")
            }
        }

        @Test("the next ring past the third shows at the card's edge")
        func nextRingPeeks() {
            for width: CGFloat in [329, 376] {
                let tile = TodayScoreRowLayout.scrollTileWidth(rowWidth: width, inView: 3)
                let diameter = TodayScoreRowLayout.scrollRingDiameter(rowWidth: width)
                let inset = HLLayout.cardInset
                let fourthRing = inset + 3 * (tile + TodayScoreRowLayout.ringSpacing) + (tile - diameter) / 2
                let seen = width + 2 * inset - fourthRing
                // A sliver of it, never most of it, and three whole rings before it.
                #expect(seen > 0)
                #expect(seen < diameter / 2)
                #expect(inset + 2 * (tile + TodayScoreRowLayout.ringSpacing) + (tile + diameter) / 2 <= width + inset)
            }
        }

        @Test("iPad and Duo keep one still line where every ring fits and scroll where it does not")
        func widerRows() {
            // Every ring at the ring role's minimum (128) or more: one still line.
            for width: CGFloat in [968, 1000, 1344] {
                #expect(TodayScoreRowLayout.arrangement(count: 6, rowWidth: width) == .fits)
            }
            // iPad mini upright (712 in the card): five fit, six scroll with five in view.
            #expect(TodayScoreRowLayout.arrangement(count: 5, rowWidth: 712) == .fits)
            guard case let .scrolls(inView, tile) = TodayScoreRowLayout.arrangement(count: 6, rowWidth: 712) else {
                Issue.record("six rings at 712 do not scroll")
                return
            }
            #expect(inView == 5)
            #expect(tile >= TodayScoreRowLayout.lineTileMinimum)
            // Duo inside: four fit, five scroll with four in view.
            #expect(TodayScoreRowLayout.arrangement(count: 4, rowWidth: 605) == .fits)
            guard case let .scrolls(duoInView, duoTile) = TodayScoreRowLayout.arrangement(count: 5, rowWidth: 605) else {
                Issue.record("five rings at 605 do not scroll")
                return
            }
            #expect(duoInView == 4)
            #expect(duoTile >= TodayScoreRowLayout.sharedRingDiameter)
        }

        @Test("the server's short line joins the name from the second stage on, never on the phone")
        func lineFromTheSecondStage() {
            for width: CGFloat in [256, 329, 376, 434, 508, 584] {
                #expect(!TodayScoreRowLayout.showsLine(rowWidth: width, textSize: .large), "\(width)")
            }
            for width: CGFloat in [616, 680, 770, 968, 1216] {
                #expect(TodayScoreRowLayout.showsLine(rowWidth: width, textSize: .large), "\(width)")
            }
            // The accessibility sizes stand in lines, the line stays on the page.
            #expect(!TodayScoreRowLayout.showsLine(rowWidth: 680, textSize: .accessibility3))
        }
    }

#endif
