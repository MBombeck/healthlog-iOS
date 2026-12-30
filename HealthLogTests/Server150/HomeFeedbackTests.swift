// App-target symbols (the Home views, the router) aren't in the SPM library;
// skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// Alex's walk of 28 Nov 2026 over the start page without the ask card
    /// (a server without `daily.asks`): nothing under the health score's
    /// ring, a sentence that is never cut and opens the daily briefing, a
    /// heading and a destination on every morning card, no "Log a symptom"
    /// on Home, no cross on the capture sheet, the next dose by name in "To
    /// do today", and the emergency card's ask.
    @MainActor
    @Suite("Alex's feedback 28 Nov: Home without the ask card", .serialized, .mockURLSession)
    struct HomeFeedbackTests {
        private typealias Fx = HomeDFixtures

        private static let setterLine = "Blutdruck braucht Aufmerksamkeit"

        private func score(_ extra: String = "") throws -> DailyDigest.Score {
            let json = #"{"value":72,"band":"green","numberBand":"green","delta":null,"bandSetter":"bloodPressure","bandSetterBand":"yellow"\#(extra)}"#
            return try JSONDecoder.hlDefault.decode(DailyDigest.Score.self, from: Data(json.utf8))
        }

        // MARK: - 1. Nothing under the ring

        @Test("the ring says nothing of the setter, the score's page does")
        func noSetterUnderTheRing() throws {
            let setter = try score(#","bandSetterLine":"\#(Self.setterLine)""#)
            let digest = try Fx.digest(asks: nil)
            let detail = TodayHeroScoreRing.ringAccessibilityDetail(score: setter, digest: digest) ?? ""
            #expect(!detail.contains(Self.setterLine))
            let label = TodayHeroScoreRing.ringAccessibilityLabel(score: setter, digest: digest)
            #expect(!label.contains(Self.setterLine))
            // The ring keeps the number's colour, as the score row does.
            #expect(TodayHeroScoreRing.ringTone(setter) == .healthScore(.green))
            // The score's page carries the line.
            let page = HealthScore(score: 72, band: .green, delta: nil, bandSetterBand: .yellow, bandSetterLine: Self.setterLine)
            #expect(ScoreDetailModel.health(page, report: nil).explanation.first == Self.setterLine)
        }

        // MARK: - 2. The sentence

        @Test("a tap on the sentence opens the daily briefing on the Insights overview")
        func sentenceOpensBriefing() {
            let router = AppRouter()
            let before = router.insightsRootRequestCount
            TodayMorningPresentation.openBriefing(router)
            #expect(router.selectedTab == .insights)
            #expect(router.insightsRootRequestCount == before &+ 1)
        }

        // MARK: - Headings and destinations of the morning cards

        @Test("every morning card leads to its page: last night sleep, today different readiness")
        func cardTargets() throws {
            let morning = try Fx.morning(#"""
            {"lead":{"rank":8,"key":"in_range","text":"x","language":"de"},
             "cards":[
               {"kind":"night","title":"Letzte Nacht","ring":{"score":74,"band":"yellow","fresh":true,"asOfDay":"2026-11-28"},
                "lines":[{"text":"6 Std. 25 Min.","href":null}],"sourceValues":[],"href":"/insights/scores/sleep"},
               {"kind":"today_different","title":"Heute anders","ring":{"score":81,"band":"green","fresh":true,"asOfDay":"2026-11-28"},
                "lines":[{"text":"Bereitschaft im guten Bereich","href":null}],"sourceValues":[],"href":"/insights/scores/readiness"}],
             "generatedAt":"2026-11-28T06:00:00.000Z"}
            """#)
            let night = try #require(morning.cards.first { $0.kindToken == .night })
            #expect(TodayMorningPresentation.target(for: night) == .score(.sleep))
            let today = try #require(morning.cards.first { $0.kindToken == .todayDifferent })
            #expect(today.ring != nil)
            #expect(TodayMorningPresentation.target(for: today) == .score(.readiness))
            #expect(TodayMorningPresentation.accessibilityHint(for: night) != nil)
            #expect(TodayMorningPresentation.accessibilityHint(for: today) != nil)
        }

        @Test("values out of range: the card opens Insights, a linked line its value's page")
        func outsideCardAndLines() throws {
            let json = #"""
            {"lead":{"rank":1,"key":"vital_outside","text":"x","language":"de"},
             "cards":[{"kind":"today_different","title":"Heute anders","ring":null,
               "lines":[{"text":"Ruhepuls 72, über deinem Bereich","href":"/insights/resting-heart-rate"},
                        {"text":"Atemfrequenz 19","href":null}],
               "sourceValues":[],"href":"/insights"}],
             "generatedAt":"2026-11-28T06:00:00.000Z"}
            """#
            let card = try #require(try Fx.morning(json).cards.first)
            #expect(TodayMorningPresentation.target(for: card) == .route(.insightsOverview))
            #expect(TodayMorningPresentation.target(for: card.lines[0]) == .route(.insights(slug: "resting-heart-rate")))
            #expect(TodayMorningPresentation.target(for: card.lines[1]) == .none)
            #expect(TodayMorningPresentation.accessibilityHint(for: card) == String(localized: "dashboard.morning.opensInsights"))

            let router = AppRouter()
            TodayMorningPresentation.open(.insights(slug: "resting-heart-rate"), router: router)
            #expect(router.selectedTab == .insights)
        }

        @Test("the health score opens its own page without a read, a derived score through the store")
        func scorePages() async {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "0.14.1",
                buildNumber: "1"
            )
            // The health score's page needs no read: nothing reaches the network.
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DerivedInsightsStore(repo: DerivedMetricsRepository(api: api))
            #expect(await TodayScoreDetail.detail(for: .health, in: store) == .healthScore)
            var shown: InsightsScoreCardDetail?
            TodayScoreDetail.open(.health, store: store, router: AppRouter()) { shown = $0 }
            #expect(shown == .healthScore)
        }

        // MARK: - 3. No "Log a symptom" on Home

        @Test("the quick actions keep only the page's own arrangement")
        func noSymptomRow() {
            let footer = DashboardQuickActionsFooter(onShowCustomize: {})
            let labels = Mirror(reflecting: footer).children.compactMap(\.label)
            #expect(labels == ["onShowCustomize"])
        }

        // MARK: - 4. The capture sheet

        @Test("the capture sheet has no cross and is never locked against a swipe down")
        func captureSheetWithoutCross() {
            #expect(!CapturePickerSheet.showsCloseButton)
            // Nothing typed, nothing to lose: the swipe down always leaves.
            #expect(HLSheetBar.closeStep(isDirty: false, isBusy: false) == .leaves)
        }

        // MARK: - To do today: the next dose

        private static let now = Date(timeIntervalSince1970: 1_795_000_000)

        private func count(scheduled: Int, taken: Int, open: Int, ids: Set<String> = ["m1"]) -> MedicationTodayState {
            .confirmed(MedicationTodayCount(scheduled: scheduled, taken: taken, open: open, openMedicationIds: ids))
        }

        private func candidate(
            _ name: String,
            state: String? = nil,
            target: Date? = nil,
            overdueSince: Date? = nil,
            nextDueAt: Date? = nil,
            overdue: Bool = false
        ) -> TodayMedicationLine.Candidate {
            let dose = target.map {
                ComplianceCurrentDose(targetAt: $0, state: state, dueAt: $0, overdueSince: overdueSince, missedAfter: nil)
            }
            return .init(name: name, currentDose: dose, nextDueAt: nextDueAt, nextDueOverdue: overdue)
        }

        @Test("due: the next dose by name and time")
        func lineDue() {
            let at = Self.now.addingTimeInterval(3600)
            let line = TodayMedicationLine.resolve(
                candidates: [candidate("Lisinopril", state: "upcoming", target: at)],
                state: count(scheduled: 2, taken: 1, open: 1),
                now: Self.now
            )
            #expect(line == .due(name: "Lisinopril", at: at, openToday: 1))
            let (name, time) = ("Lisinopril", "08:00")
            #expect(line.text { _ in time } == String(localized: "daily.morning.toDo.medication.dueAt \(name) \(time)"))
        }

        @Test("overdue: named with the time it turned overdue, ahead of a later due dose")
        func lineOverdue() {
            let since = Self.now.addingTimeInterval(-1800)
            let line = TodayMedicationLine.resolve(
                candidates: [
                    candidate("Metformin", state: "upcoming", target: Self.now.addingTimeInterval(600)),
                    candidate("Lisinopril", state: "overdue", target: since.addingTimeInterval(-3600), overdueSince: since)
                ],
                state: count(scheduled: 3, taken: 1, open: 2, ids: ["m1", "m2"]),
                now: Self.now
            )
            #expect(line == .overdue(name: "Lisinopril", since: since, openToday: 2))
        }

        @Test("overdue from the medication's own slot (nextDueOverdue, #1641) without a resolved dose")
        func lineOverdueFromSlot() {
            let due = Self.now.addingTimeInterval(-600)
            let line = TodayMedicationLine.resolve(
                candidates: [candidate("Lisinopril", nextDueAt: due, overdue: true)],
                state: count(scheduled: 1, taken: 0, open: 1),
                now: Self.now
            )
            #expect(line == .overdue(name: "Lisinopril", since: due, openToday: 1))
            // Behind without the flag the dose is inside its on-time window: due.
            let inWindow = TodayMedicationLine.resolve(
                candidates: [candidate("Lisinopril", nextDueAt: due, overdue: false)],
                state: count(scheduled: 1, taken: 0, open: 1),
                now: Self.now
            )
            #expect(inWindow == .due(name: "Lisinopril", at: due, openToday: 1))
        }

        @Test("all taken")
        func lineAllTaken() {
            let line = TodayMedicationLine.resolve(candidates: [], state: count(scheduled: 3, taken: 3, open: 0), now: Self.now)
            #expect(line == .allTaken)
            #expect(line.text() == String(localized: "daily.morning.toDo.medication.allTaken"))
        }

        @Test("last evening's open dose: today is taken, or has none, and still not all is")
        func lineFromLastEvening() {
            let late = Self.now.addingTimeInterval(-2400)
            var evening = candidate("Lisinopril")
            evening.medicationId = "m1"
            evening.tapSlot = late
            for state in [count(scheduled: 1, taken: 1, open: 0), count(scheduled: 0, taken: 0, open: 0)] {
                let line = TodayMedicationLine.resolve(candidates: [evening], state: state, now: Self.now)
                #expect(line == .due(name: "Lisinopril", at: late, openToday: 0))
                #expect(line.isFromLastEvening)
                #expect(TodayMedicationLine.medicationId(candidates: [evening], state: state, now: Self.now) == "m1")
            }
        }

        @Test("nothing planned, or nothing confirmed yet: the server's words stand")
        func lineNothingPlanned() {
            #expect(TodayMedicationLine.resolve(candidates: [], state: count(scheduled: 0, taken: 0, open: 0), now: Self.now) == .none)
            #expect(TodayMedicationLine.resolve(candidates: [], state: .unknown, now: Self.now) == .none)
            #expect(TodayMedicationLine.resolve(candidates: [], state: .unconfirmed(scheduled: 2), now: Self.now) == .none)
            #expect(TodayMedicationLine.none.text() == nil)
        }

        @Test("several open: the count stands only as a short addition, from two on")
        func lineSeveralOpen() {
            let at = Self.now.addingTimeInterval(3600)
            let one = TodayMedicationLine.due(name: "Lisinopril", at: at, openToday: 1).text { _ in "08:00" }
            let three = TodayMedicationLine.due(name: "Lisinopril", at: at, openToday: 3).text { _ in "08:00" }
            let (name, time) = ("Lisinopril", "08:00")
            let base = String(localized: "daily.morning.toDo.medication.dueAt \(name) \(time)")
            #expect(one == base)
            let open = 3
            #expect(three == String(localized: "daily.morning.toDo.medication.withRest \(base) \(open)"))
            #expect(three != base)
        }

        @Test("the medications row of To do today carries the line, other rows stay")
        func toDoCarriesTheLine() throws {
            let json = #"""
            { "generatedAt": "2026-11-28T07:00:00.000Z", "phase": "final", "sleepPending": false,
              "score": null, "topSignal": null, "briefingLead": null, "line": "",
              "today": [{"kind":"medication","label":"Medikamente","value":"0 von 5 genommen","href":null}],
              "worthALook": [] }
            """#
            let digest = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(json.utf8))
            let entries = TodayMorningPresentation.toDoEntries(digest, medicationLine: .allTaken)
            guard case let .fact(row) = try #require(entries.first) else {
                Issue.record("the medications row is missing")
                return
            }
            #expect(row.title == "Medikamente")
            #expect(row.detail == String(localized: "daily.morning.toDo.medication.allTaken"))
            // Without a line the server's words stand.
            let plain = TodayMorningPresentation.toDoEntries(digest)
            if case let .fact(row) = try #require(plain.first) { #expect(row.detail == "0 von 5 genommen") }
        }

        // MARK: - The emergency card's ask

        private static let walletAskJSON = #"""
        [{ "kind": "emergency_wallet", "tier": "due", "itemKey": "emergency_wallet:card-1",
           "title": "Notfallkarte", "body": "In Wallet legen", "subject": null, "futureField": {"x": 1},
           "actions": [
             { "labelKey": "daily.action.add", "intent": "emergency.wallet.add", "href": "/about-me#wallet", "extra": true },
             { "labelKey": "daily.action.later", "intent": "ask.later:ask-later:2026-11-28:emergency_wallet:card-1" } ],
           "learnMore": null }]
        """#

        @Test("the emergency card's ask: Add goes the Wallet way, Later is the day's later")
        func emergencyWalletAsk() throws {
            let ask = try #require(try Fx.asks(Self.walletAskJSON).first)
            #expect(ask.kindToken == .emergencyWallet)
            #expect(TodayAskRoute.resolve(ask.actions[0], kind: ask.kind) == .emergencyWallet)
            #expect(TodayAskRoute
                .resolve(ask.actions[1], kind: ask.kind) == .later(dismissKey: "ask-later:2026-11-28:emergency_wallet:card-1"))
            #expect(TodayAskRoute.laterAction(of: ask) == ask.actions[1])
            #expect(!TodayAskRoute.emergencyWallet.takesRowAway)
            // Whatever the server names the intent, the kind decides.
            let other = DailyPriorityItem.Action(labelKey: "daily.action.add", intent: "something.new", href: nil)
            #expect(TodayAskRoute.resolve(other, kind: "emergency_wallet") == .emergencyWallet)
            // Another kind with an unknown intent still goes nowhere.
            #expect(TodayAskRoute.resolve(other, kind: "sync_issue") == .none)
        }
    }

#endif
