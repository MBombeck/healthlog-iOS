// App-target symbols (the Home views, the layout store) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **The morning block as the server specifies it** (server 1.50, dev
    /// #203, the server team's answers of 25.11.): the compact health score
    /// ring stays beside the sentence, a third card "To do today" carries the
    /// digest's rows (the facts as text, the hints with their actions and
    /// swipe; three stand, the rest unfolds in place) and "Worth a look" is
    /// not shown under it again; "Show the top card" off hides the
    /// whole block; a card's `title` from the server wins over the app's own
    /// name, which is only the fallback.
    @MainActor
    @Suite("Server 1.50: the morning block's layout")
    struct MorningBlockLayoutTests {
        // MARK: - Fixtures

        private struct Envelope: Decodable {
            let data: DailyMorning
        }

        private static func morning(_ json: String) throws -> DailyMorning {
            try JSONDecoder.hlDefault.decode(Envelope.self, from: Data(#"{"data":\#(json),"error":null}"#.utf8)).data
        }

        private static func digest(_ json: String) throws -> DailyDigest {
            try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(json.utf8))
        }

        /// The German morning of a 1.50 server with the worded titles.
        nonisolated static let titledJSON = #"""
        {
          "lead": { "rank": 7, "key": "night_notable", "text": "Kürzere Nacht als sonst.", "language": "de" },
          "cards": [
            { "kind": "night", "titleKey": "daily.morningCard.title.night", "title": "Letzte Nacht",
              "ring": { "score": 81, "band": "green", "fresh": true, "asOfDay": "2026-11-26" },
              "lines": [{ "text": "6 Std. 10 Min., kürzer als sonst", "href": null }],
              "sourceValues": [], "href": "/insights/scores/sleep" },
            { "kind": "today_different", "titleKey": "daily.morningCard.title.todayDifferent", "title": "Heute anders",
              "ring": { "score": 64, "band": "yellow", "fresh": true, "asOfDay": "2026-11-26" },
              "lines": [], "sourceValues": [], "href": "/insights/scores/readiness" }
          ],
          "toDo": { "titleKey": "daily.morningCard.title.toDo", "title": "Heute zu tun" },
          "generatedAt": "2026-11-26T07:00:00.000Z"
        }
        """#

        /// A 1.50 morning from before the titles: no `titleKey`, no `title`,
        /// no `toDo`.
        nonisolated static let untitledJSON = #"""
        {
          "lead": { "rank": 10, "key": "nothing", "text": "Nothing stands out.", "language": "en" },
          "cards": [
            { "kind": "night", "ring": null, "lines": [{ "text": "7 h 20 min", "href": null }],
              "sourceValues": [], "href": "/insights/sleep" },
            { "kind": "today_different", "ring": { "score": 70, "band": "green", "fresh": true, "asOfDay": "2026-11-26" },
              "lines": [], "sourceValues": [], "href": "/insights/scores/readiness" }
          ],
          "generatedAt": "2026-11-26T07:00:00.000Z"
        }
        """#

        /// A digest with a score, every kind of fact and three hints: five
        /// rows for "To do today".
        nonisolated static let fullDigestJSON = #"""
        {
          "generatedAt": "2026-11-26T07:00:00Z",
          "phase": "final",
          "sleepPending": false,
          "score": { "value": 78, "band": "green", "delta": 2, "steadyWeeks": 3 },
          "line": "A calm day.",
          "worthALook": [
            { "kind": "dose_window", "title": "Medication due", "body": "Lisinopril is due today.", "status": "warning",
              "actions": [{ "labelKey": "daily.action.logDose", "intent": "dose.log", "href": "/medications" }],
              "moduleKey": "medications" },
            { "kind": "coach_checkin", "title": "Still on your walking plan?", "body": "Day 5 of 14.", "status": "info",
              "actions": [{ "labelKey": "daily.action.keep", "intent": "coach.checkin.keep:plan_1", "href": null },
                          { "labelKey": "daily.action.letGo", "intent": "coach.checkin.letGo:plan_1", "href": null }] },
            { "kind": "milestone", "itemKey": "milestone:30d", "title": "30 days logged", "body": "", "status": "success",
              "actions": [] }
          ],
          "today": [
            { "kind": "sleep", "label": "Sleep", "value": "7 h 20 min, close to your usual", "href": "/insights/sleep" },
            { "kind": "cycle", "label": "Cycle", "value": "Day 12", "href": "/cycle", "moduleKey": "cycle" },
            { "kind": "medications", "label": "Medications", "value": "3 of 5 taken", "href": "/medications", "moduleKey": "medications" },
            { "kind": "vitals", "label": "Vitals", "value": "3 in range", "href": "/insights" }
          ]
        }
        """#

        /// The same day without a score and with one hint: three rows.
        nonisolated static let shortDigestJSON = #"""
        {
          "generatedAt": "2026-11-26T07:00:00Z",
          "phase": "final",
          "sleepPending": false,
          "score": null,
          "line": "A calm day.",
          "worthALook": [
            { "kind": "preventive_care", "title": "Check-up due", "body": "Dentist", "status": "info", "actions": [] }
          ],
          "today": [
            { "kind": "medications", "label": "Medications", "value": "3 of 5 taken", "href": "/medications", "moduleKey": "medications" },
            { "kind": "cycle", "label": "Cycle", "value": "Day 12", "href": "/cycle", "moduleKey": "cycle" }
          ]
        }
        """#

        private nonisolated static func source(_ relativePath: String, file: String = #filePath) throws -> String {
            let root = URL(fileURLWithPath: file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
        }

        /// The text of one declaration, from its signature to its closing
        /// brace: a type's at the start of a line, a member's indented once.
        private nonisolated static func block(_ start: String, in source: String) -> String? {
            guard let from = source.range(of: start) else { return nil }
            let rest = source[from.upperBound...]
            let closing = start.hasPrefix("struct ") ? "\n}\n" : "\n    }\n"
            let end = rest.range(of: closing)?.lowerBound ?? rest.endIndex
            return String(rest[..<end])
        }

        // MARK: - The ring stays beside the sentence

        @Test("with a score the ring stands beside the sentence, above it at large text, and without one the sentence is alone")
        func ringStaysBesideSentence() throws {
            #expect(TodayMorningPresentation.leadLayout(hasScore: true, stacked: false) == .columnBesideRing)
            #expect(TodayMorningPresentation.leadLayout(hasScore: true, stacked: true) == .columnAboveRing)
            #expect(TodayMorningPresentation.leadLayout(hasScore: false, stacked: false) == .columnFullWidth)
            #expect(try TodayHeroCard.availableScore(Self.digest(Self.fullDigestJSON))?.value == 78)
            #expect(try TodayHeroCard.availableScore(Self.digest(Self.shortDigestJSON)) == nil)
        }

        @Test("the sentence's card draws the hero's own score ring, not a second build of it")
        func leadCardUsesHeroRing() throws {
            let morning = try Self.source("HealthLog/Screens/Dashboard/TodayMorning.swift")
            let lead = try #require(Self.block("struct TodayMorningLeadCard: View {", in: morning))
            #expect(lead.contains("TodayHeroScoreRing(digest: digest"))
            let hero = try Self.source("HealthLog/Screens/Dashboard/TodayHeroCard.swift")
            let card = try #require(Self.block("struct TodayHeroCard: View {", in: hero))
            #expect(card.contains("TodayHeroScoreRing(digest: digest"))
        }

        // MARK: - To do today

        private static func hints(_ entries: [TodayMorningPresentation.ToDoEntry]) -> [DailyPriorityItem] {
            entries.compactMap { entry in
                if case let .hint(item) = entry { return item }
                return nil
            }
        }

        @Test("To do today: the medications fact and the cycle day as text, then each digest row as delivered")
        func toDoEntriesInOrder() throws {
            let digest = try Self.digest(Self.fullDigestJSON)
            let entries = TodayMorningPresentation.toDoEntries(digest)
            #expect(Array(entries.prefix(2)) == [
                .fact(.init(title: "Medications", detail: "3 of 5 taken", isMedications: true)),
                .fact(.init(title: "Cycle", detail: "Day 12"))
            ])
            // The rows keep kind, itemKey and actions exactly as the digest has them.
            #expect(Self.hints(entries) == digest.rail)
            #expect(Self.hints(entries).map(\.kind) == ["dose_window", "coach_checkin", "milestone"])
        }

        @Test(
            "the rows keep their actions: the dose hint opens the intake sheet, the check-in keeps its answers, a milestone is swiped away"
        )
        func hintsKeepActions() throws {
            let hints = try Self.hints(TodayMorningPresentation.toDoEntries(Self.digest(Self.fullDigestJSON)))
            let dose = try #require(hints.first { $0.kind == "dose_window" })
            guard case let .wholeCard(action) = PriorityRailCardAffordance.resolve(dose.boundedActions) else {
                Issue.record("the dose hint should be the button itself")
                return
            }
            #expect(TodayHeroActionRoute.resolve(intent: action.intent, href: action.href) == .intakes)

            let checkin = try #require(hints.first { $0.kind == "coach_checkin" })
            guard case let .buttons(answers) = PriorityRailCardAffordance.resolve(checkin.boundedActions) else {
                Issue.record("the check-in should keep its answer buttons")
                return
            }
            #expect(answers.map { TodayHeroActionRoute.resolve(intent: $0.intent, href: $0.href) } == [
                .coachKeep(planId: "plan_1"), .coachLetGo(planId: "plan_1")
            ])

            let milestone = try #require(hints.first { $0.kind == "milestone" })
            #expect(milestone.isDismissible)
            #expect(!dose.isDismissible)
        }

        @Test("the card draws every row with the one row of the start page and routes it through the host")
        func toDoCardUsesHomeRow() throws {
            let toDo = try Self.source("HealthLog/Screens/Dashboard/TodayToDo.swift")
            let card = try #require(Self.block("struct TodayMorningToDoCard: View {", in: toDo))
            #expect(card.contains("TodayToDoRow("))
            #expect(card.contains("HLHomeCardStack(verbatim: title)"))
            #expect(card.contains("spacing: HLLayout.homeRowSpacing"))
            #expect(!card.contains("PriorityRailCard("))
            let row = try #require(Self.block("struct TodayToDoRow: View {", in: toDo))
            // Title over meta line, no symbol; the swipe on both sides.
            #expect(row.contains("HLHomeRowLabels("))
            #expect(row.contains(".hlSwipeActions("))
            #expect(!row.contains("HLRowGlyph"))
            let hero = try Self.source("HealthLog/Screens/Dashboard/TodayHeroCard.swift")
            let block = try #require(Self.block("private func morningBlock(", in: hero))
            #expect(block.contains("onCommand: handleToDo"))
            #expect(block.contains("TodayToDoSnooze.visible("))
        }

        @Test("three rows stand, the rest unfolds in place and folds again")
        func threeRowsThenUnfold() throws {
            let entries = try TodayMorningPresentation.toDoEntries(Self.digest(Self.fullDigestJSON))
            #expect(entries.count == 5)
            #expect(TodayMorningPresentation.toDoVisibleRows == 3)
            #expect(TodayMorningPresentation.toDoFolds(entries))
            #expect(TodayMorningPresentation.shownToDoEntries(entries, expanded: false) == Array(entries.prefix(3)))
            #expect(TodayMorningPresentation.shownToDoEntries(entries, expanded: true) == entries)
            // Every row keeps its own identity, so a dismissed one leaves no gap.
            #expect(Set(TodayMorningPresentation.ids(entries)).count == entries.count)

            // Three rows or fewer: everything stands and no link is offered.
            let short = try TodayMorningPresentation.toDoEntries(Self.digest(Self.shortDigestJSON))
            #expect(short.count == 3)
            #expect(!TodayMorningPresentation.toDoFolds(short))
            #expect(TodayMorningPresentation.shownToDoEntries(short, expanded: false) == short)
        }

        @Test("the link unfolds under the card with the shared quiet link, not a button or a sheet")
        func unfoldLinkIsTheSharedLink() throws {
            let toDo = try Self.source("HealthLog/Screens/Dashboard/TodayToDo.swift")
            let card = try #require(Self.block("struct TodayMorningToDoCard: View {", in: toDo))
            #expect(card.contains("HLLinkButton("))
            #expect(card.contains(#"expanded ? "daily.morning.toDo.showFewer" : "daily.morning.toDo.showMore""#))
            #expect(card.contains("isExpanded: expanded"))
            #expect(!card.contains(".sheet("))
        }

        @Test("every hint stands once, in To do today; Worth a look is not drawn under the morning again")
        func noSecondWorthALookList() throws {
            let digest = try Self.digest(Self.fullDigestJSON)
            let hints = Self.hints(TodayMorningPresentation.toDoEntries(digest))
            for item in digest.rail {
                #expect(hints.count(where: { $0 == item }) == 1, "\(item.title)")
            }
            let hero = try Self.source("HealthLog/Screens/Dashboard/TodayHeroCard.swift")
            let block = try #require(Self.block("private func morningBlock(", in: hero))
            #expect(block.contains("TodayMorningToDoCard("))
            #expect(!block.contains("TodayHeroWorthALookSection"))
            // The digest's own read keeps its section, unchanged.
            let loaded = try #require(Self.block("private var loaded: some View {", in: hero))
            #expect(loaded.contains("TodayHeroWorthALookSection("))
        }

        // MARK: - Titles from the server

        @Test("a card's title from the server is shown as delivered; the app's name is only the fallback")
        func serverTitleWins() throws {
            let titled = try Self.morning(Self.titledJSON)
            #expect(titled.cards.map { $0.heading?.titleKey } == [
                "daily.morningCard.title.night", "daily.morningCard.title.todayDifferent"
            ])
            #expect(titled.cards.map(TodayMorningPresentation.title(for:)) == ["Letzte Nacht", "Heute anders"])
            #expect(titled.toDo == DailyMorning.CardTitle(titleKey: "daily.morningCard.title.toDo", title: "Heute zu tun"))
            #expect(TodayMorningPresentation.toDoTitle(titled) == "Heute zu tun")

            let untitled = try Self.morning(Self.untitledJSON)
            #expect(untitled.cards.allSatisfy { $0.heading == nil })
            #expect(untitled.toDo == nil)
            #expect(untitled.cards.map(TodayMorningPresentation.title(for:)) == [
                String(localized: "Last night"), InsightsDerivedCopy.title(for: "READINESS")
            ])
            #expect(TodayMorningPresentation.toDoTitle(untitled) == String(localized: "daily.morning.toDo"))
        }

        @Test("the merged contract (a49c801dc) decodes: every card carries titleKey and title, the morning carries toDo")
        func mergedContractDecodes() throws {
            // `DailyMorning` requires lead, cards, toDo and generatedAt;
            // `DailyMorningCard` requires kind, titleKey, title, ring, lines,
            // sourceValues and href; titleKey is the closed set of three.
            let keys = ["daily.morningCard.title.night", "daily.morningCard.title.todayDifferent"]
            let morning = try Self.morning(Self.titledJSON)
            #expect(morning.cards.compactMap { $0.heading?.titleKey } == keys)
            #expect(morning.cards.allSatisfy { $0.heading?.title?.isEmpty == false })
            #expect(morning.toDo?.titleKey == "daily.morningCard.title.toDo")
            #expect(morning.cards.map(\.kindToken) == [.night, .todayDifferent])
            #expect(morning.cards[0].ring?.shownScore == 81)
            #expect(morning.cards[1].ring?.shownBand == "yellow")
        }

        @Test("titles decode tolerantly: an empty or malformed title falls back, a bad toDo never fails the morning")
        func titlesDecodeTolerantly() throws {
            let morning = try Self.morning(#"""
            {"lead":{"rank":10,"key":"nothing","text":"Nothing yet.","language":"en"},
             "cards":[{"kind":"night","titleKey":"daily.morningCard.title.night","title":"","ring":null,
                       "lines":[{"text":"Not here yet","href":null}],"sourceValues":[],"href":"/insights/sleep"},
                      {"kind":"today_different","titleKey":7,"title":["no"],"ring":null,
                       "lines":[{"text":"Pulse: 92 today","href":null}],"sourceValues":[],"href":"/insights"}],
             "toDo":"Heute zu tun",
             "generatedAt":"x"}
            """#)
            #expect(morning.cards.count == 2)
            // An empty title keeps its key but no words: the app names the card.
            #expect(morning.cards[0].heading == DailyMorning.CardTitle(titleKey: "daily.morningCard.title.night", title: nil))
            #expect(TodayMorningPresentation.title(for: morning.cards[0]) == String(localized: "Last night"))
            #expect(morning.cards[1].heading == nil)
            #expect(TodayMorningPresentation.title(for: morning.cards[1]) == String(localized: "daily.morning.differentToday"))
            #expect(morning.toDo == nil)
            #expect(TodayMorningPresentation.toDoTitle(morning) == String(localized: "daily.morning.toDo"))
        }

        // MARK: - Show the top card

        @Test("todayCardVisible decodes, an absent or malformed value shows the card, only false hides it")
        func todayCardVisibleDecodes() throws {
            func layout(_ extra: String) throws -> DashboardWidgetLayout {
                try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(#"{"version":1,"widgets":[]\#(extra)}"#.utf8))
            }
            #expect(try layout("").todayCardVisible == nil)
            #expect(try layout("").resolvedTodayCardVisible)
            #expect(try layout(#","todayCardVisible":true"#).resolvedTodayCardVisible)
            #expect(try layout(#","todayCardVisible":false"#).todayCardVisible == false)
            #expect(try !layout(#","todayCardVisible":false"#).resolvedTodayCardVisible)
            #expect(try layout(#","todayCardVisible":"no""#).resolvedTodayCardVisible)
        }

        @Test("todayCardVisible is sent only by its own save; an unrelated save omits it")
        func todayCardVisibleEncodes() throws {
            let base = DashboardWidgetLayout(widgets: [])
            let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any]
            #expect(plain?["todayCardVisible"] == nil)
            let off = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(base.settingTodayCardVisible(false))
            ) as? [String: Any]
            #expect(off?["todayCardVisible"] as? Bool == false)
            #expect(!base.settingTodayCardVisible(false).resolvedTodayCardVisible)
        }

        @Test("Home reads the digest itself, for the ask card and for a hero that is away")
        func digestIsReadFromThePage() {
            #expect(TodayHomeDReads.readsDigest(isOn: true, topCardVisible: false))
            #expect(TodayHomeDReads.readsDigest(isOn: false, topCardVisible: true))
            #expect(!TodayHomeDReads.readsDigest(isOn: false, topCardVisible: false))
        }

        @Test("Show the top card off takes the whole block away on Home; the tiles and the compliance ring stay")
        func todayCardVisibleHidesBlock() throws {
            // The gate moved with the hero into the top of Home's own host,
            // which Home mounts in the hero's place (server 1.50, `daily.asks`).
            let home = try Self.source("HealthLog/Screens/Dashboard/DashboardScreen.swift")
            #expect(home.contains("TodayTopHost("))
            #expect(!home.contains("TodayHeroHost("))
            let screen = try Self.source("HealthLog/Screens/Dashboard/TodayHomeDHost.swift")
            let gate = try #require(screen.range(of: "} else if layoutStore.todayCardVisible {"))
            let host = try #require(screen.range(of: "TodayHeroHost(", range: gate.upperBound ..< screen.endIndex))
            // The host is the first thing inside the gate.
            let between = screen[gate.upperBound ..< host.lowerBound]
            #expect(between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            // A hidden top card names no medications, so the ring stands.
            let slots = try Self.source("HealthLog/Screens/Dashboard/Sub/DashboardSlots.swift")
            #expect(slots.contains("let heroNames = layoutStore.todayCardVisible"))
            #expect(slots.contains("&& ComplianceRingCard.heroNamesMedications(digestStore.digest)"))
            #expect(slots.contains("heroNamesMedications: heroNames"))
            let card = try Self.source("HealthLog/Screens/Dashboard/ComplianceRingCard.swift")
            #expect(card.contains("&& !heroNamesMedications"))
        }
    }

#endif
