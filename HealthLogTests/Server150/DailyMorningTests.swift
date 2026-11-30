// App-target symbols (APIClient, stores, the Home views) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    // swiftlint:disable force_unwrapping

    /// **Server 1.50.0 (#203, server PR #1534)**: `GET /api/daily/morning`
    /// against `DailyMorning` in `docs/api/openapi.yaml` of release/v1.50.0
    /// at the merge a49c801dc, the presentation of its cards on Home, and the gate on
    /// `daily.morning`: a 1.49 server is never asked and Home keeps the
    /// digest's read exactly as before.
    @MainActor
    @Suite("Server 1.50: the morning read", .serialized, .mockURLSession)
    struct DailyMorningTests {
        /// The example of the issue, with the instants filled in.
        nonisolated static let issueJSON = #"""
        {
          "lead": { "rank": 3, "key": "vital_outside", "text": "Resting heart rate averages 61 bpm today, above your usual range (52 to 57 bpm).", "language": "en" },
          "cards": [
            { "kind": "night", "ring": { "score": 81, "band": "green", "fresh": true, "asOfDay": "2026-11-26" },
              "lines": [{ "text": "7 h 20 min, close to your usual", "href": null }],
              "sourceValues": [{ "source": "OURA", "label": "Oura sleep score", "value": 84, "scaleMax": 100, "measuredAt": "2026-11-26T05:40:00.000Z" }],
              "href": "/insights/scores/sleep" },
            { "kind": "today_different", "ring": { "score": null, "band": null, "fresh": false, "asOfDay": "2026-11-24" },
              "lines": [{ "text": "Last 72 on Nov 24", "href": null }],
              "sourceValues": [{ "source": "WHOOP", "label": "WHOOP Recovery", "value": 71, "scaleMax": 100, "measuredAt": "2026-11-26T06:02:00.000Z" }],
              "href": "/insights/scores/readiness" }
          ],
          "generatedAt": "2026-11-26T07:00:00.000Z"
        }
        """#

        /// A Polar morning in Rest mode: a fresh readiness without a band,
        /// Nightly Recharge on its own 1 to 6 scale.
        nonisolated static let polarRestJSON = #"""
        {
          "lead": { "rank": 1, "key": "rest_mode", "text": "Rest mode, day 2.", "language": "en" },
          "cards": [
            { "kind": "today_different", "ring": { "score": 64, "band": null, "fresh": true, "asOfDay": "2026-11-26" },
              "lines": [{ "text": "Heart rate variability: 48 of 100", "href": null }],
              "sourceValues": [{ "source": "POLAR", "label": "Polar Nightly Recharge", "value": 4, "scaleMax": 6, "measuredAt": "2026-11-26T05:10:00.000Z" }],
              "href": "/insights/scores/readiness" }
          ],
          "generatedAt": "2026-11-26T07:00:00.000Z"
        }
        """#

        private struct Envelope: Decodable {
            let data: DailyMorning
        }

        private static func decode(_ json: String) throws -> DailyMorning {
            try JSONDecoder.hlDefault.decode(Envelope.self, from: Data(#"{"data":\#(json),"error":null}"#.utf8)).data
        }

        private static func card(
            kind: String = "today_different",
            ring: DailyMorning.Ring? = nil,
            lines: [String] = [],
            sourceValues: [DailyMorning.SourceValue] = [],
            href: String = "/insights"
        ) -> DailyMorning.Card {
            DailyMorning.Card(
                kind: kind,
                ring: ring,
                lines: lines.map { DailyMorning.Line(text: $0, href: nil) },
                sourceValues: sourceValues,
                href: href
            )
        }

        // MARK: - Wire contract

        @Test("the example of the contract decodes as delivered")
        func decodesIssueExample() throws {
            let morning = try Self.decode(Self.issueJSON)
            #expect(morning.lead.rank == 3)
            #expect(morning.lead.keyToken == .vitalOutside)
            #expect(morning.lead.text == "Resting heart rate averages 61 bpm today, above your usual range (52 to 57 bpm).")
            #expect(morning.lead.language == "en")
            #expect(morning.cards.map(\.kindToken) == [.night, .todayDifferent])

            let night = morning.cards[0]
            #expect(night.ring == DailyMorning.Ring(score: 81, band: "green", fresh: true, asOfDay: "2026-11-26"))
            #expect(night.lines == [DailyMorning.Line(text: "7 h 20 min, close to your usual", href: nil)])
            #expect(night.sourceValues.first?.label == "Oura sleep score")
            #expect(night.sourceValues.first?.scaleMax == 100)
            #expect(night.href == "/insights/scores/sleep")

            let today = morning.cards[1]
            #expect(today.ring == DailyMorning.Ring(score: nil, band: nil, fresh: false, asOfDay: "2026-11-24"))
            #expect(today.lines.map(\.text) == ["Last 72 on Nov 24"])
            #expect(today.sourceValues.first?.source == "WHOOP")
            #expect(morning.generatedAt == "2026-11-26T07:00:00.000Z")
        }

        @Test("every lead key of the contract decodes with its rank, 0 to 10")
        func everyLeadKeyDecodes() throws {
            let keys = [
                "floor", "rest_mode", "coincident", "vital_outside", "sleep_pending", "source_quiet",
                "readiness", "night_notable", "in_range", "planned", "nothing"
            ]
            #expect(DailyMorning.Lead.Key.allCases.map(\.rawValue) == keys)
            for (rank, key) in keys.enumerated() {
                let morning = try Self.decode(
                    #"{"lead":{"rank":\#(rank),"key":"\#(key)","text":"A sentence.","language":"de"},"cards":[],"generatedAt":"x"}"#
                )
                let token = try #require(morning.lead.keyToken, "\(key)")
                #expect(token.rawValue == key)
                #expect(token.rank == rank)
                #expect(morning.lead.rank == rank)
                // The sentence is final: shown exactly as it came.
                #expect(morning.lead.text == "A sentence.")
            }
        }

        @Test("a lead key this build does not know still decodes, raw")
        func unknownLeadKeyDecodes() throws {
            let morning = try Self.decode(
                #"{"lead":{"rank":4,"key":"something_new","text":"Neu.","language":"de"},"cards":[],"generatedAt":"x"}"#
            )
            #expect(morning.lead.key == "something_new")
            #expect(morning.lead.keyToken == nil)
            #expect(morning.lead.text == "Neu.")
        }

        @Test("a malformed card is skipped, the rest of the morning stands")
        func malformedCardIsSkipped() throws {
            let morning = try Self.decode(#"""
            {"lead":{"rank":10,"key":"nothing","text":"Nothing yet.","language":"en"},
             "cards":[{"ring":null},
                      {"kind":"night","ring":null,"lines":[{"text":"Not here yet","href":null},{"href":null}],
                       "sourceValues":[{"label":"Broken"}],"href":"/insights/scores/sleep"}],
             "generatedAt":"x"}
            """#)
            #expect(morning.cards.count == 1)
            #expect(morning.cards[0].lines.map(\.text) == ["Not here yet"])
            #expect(morning.cards[0].sourceValues.isEmpty)
            #expect(morning.cards[0].ring == nil)
        }

        // MARK: - Ring

        @Test("a fresh score shows its number and the server's band")
        func freshRingShowsNumber() throws {
            let night = try Self.decode(Self.issueJSON).cards[0]
            let ring = try #require(night.ring)
            #expect(TodayMorningPresentation.ringValueText(ring) == "81")
            #expect(TodayMorningPresentation.ringFraction(ring) == 0.81)
            #expect(TodayMorningPresentation.ringTone(ring) == .band(.good))
            #expect(
                TodayMorningPresentation.ringAccessibilityLabel(for: night)
                    == String(localized: "\(String(localized: "Sleep score")) \("81") of 100")
            )
        }

        @Test("a score that is not fresh has the empty face, no number, no band, the server's line")
        func staleRingIsEmpty() throws {
            let today = try Self.decode(Self.issueJSON).cards[1]
            let ring = try #require(today.ring)
            #expect(ring.shownScore == nil)
            #expect(ring.shownBand == nil)
            #expect(TodayMorningPresentation.ringValueText(ring) == "—")
            #expect(TodayMorningPresentation.ringFraction(ring) == 0)
            #expect(TodayMorningPresentation.ringTone(ring) == .notToday)
            #expect(TodayMorningPresentation.lines(for: today) == ["Last 72 on Nov 24"])
            // Named after its score, so the empty face is never anonymous.
            #expect(TodayMorningPresentation.title(for: today) == String(localized: "Readiness"))
            #expect(TodayMorningPresentation.ringAccessibilityLabel(for: today) == String(localized: "Readiness"))
            let label = TodayMorningPresentation.accessibilityLabel(for: today)
            #expect(!label.contains("72 of 100"))
            #expect(label.contains("Last 72 on Nov 24"))
        }

        @Test("a number sent with a stale ring is still never shown")
        func staleRingIgnoresStrayNumber() {
            let ring = DailyMorning.Ring(score: 72, band: "yellow", fresh: false, asOfDay: "2026-11-24")
            #expect(ring.shownScore == nil)
            #expect(TodayMorningPresentation.ringValueText(ring) == "—")
            #expect(TodayMorningPresentation.ringTone(ring) == .notToday)
        }

        @Test("a stale ring without a server line names the day it rests on")
        func staleRingWithoutLineNamesItsDay() throws {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
            let card = Self.card(ring: DailyMorning.Ring(score: nil, band: nil, fresh: false, asOfDay: "2026-11-24"))
            let day = try #require(WellnessScorePresentation.shortDayText("2026-11-24", calendar: calendar, language: .current))
            #expect(
                TodayMorningPresentation.lines(for: card, calendar: calendar)
                    == [String(localized: "insights.score.valuesFrom \(day)")]
            )
            // A fresh ring without lines gets no line of the app's own.
            let fresh = Self.card(ring: DailyMorning.Ring(score: 70, band: "green", fresh: true, asOfDay: "2026-11-26"))
            #expect(TodayMorningPresentation.lines(for: fresh, calendar: calendar).isEmpty)
        }

        @Test("in Rest mode a fresh score keeps its number but carries no band")
        func restModeHasNoBand() throws {
            let card = try Self.decode(Self.polarRestJSON).cards[0]
            let ring = try #require(card.ring)
            #expect(TodayMorningPresentation.ringValueText(ring) == "64")
            #expect(TodayMorningPresentation.ringTone(ring) == .neutral)
        }

        // MARK: - Device scores

        @Test("a device score stands on the vendor's scale, Polar 1 to 6, without a band")
        func sourceValueOnVendorScale() throws {
            let card = try Self.decode(Self.polarRestJSON).cards[0]
            let polar = try #require(card.sourceValues.first)
            #expect(polar.label == "Polar Nightly Recharge")
            #expect(polar.scaleMax == 6)
            #expect(
                TodayMorningPresentation.sourceValueText(polar, language: .en)
                    == String(localized: "daily.morning.sourceValue \("4") \("6")")
            )
            // A half step keeps its one decimal, in the language's own separator.
            let half = DailyMorning.SourceValue(source: "POLAR", label: "Polar Nightly Recharge", value: 4.5, scaleMax: 6, measuredAt: "")
            let halfText = TodayMorningPresentation.sourceValueText(half, language: .en)
            #expect(halfText.contains("4.5") || halfText.contains("4,5"))
            // Never "of 100" for a Polar value, never a band word.
            #expect(!TodayMorningPresentation.sourceValueText(polar, language: .en).contains("100"))
            #expect(TodayMorningPresentation.accessibilityLabel(for: card).contains("Polar Nightly Recharge"))
        }

        @Test("the card of device scores alone is named for today and has no ring")
        func sourceValuesAloneCard() {
            let whoop = DailyMorning.SourceValue(source: "WHOOP", label: "WHOOP Recovery", value: 71, scaleMax: 100, measuredAt: "")
            let card = Self.card(sourceValues: [whoop], href: "/insights/recovery")
            #expect(TodayMorningPresentation.title(for: card) == String(localized: "daily.morning.differentToday"))
            #expect(TodayMorningPresentation.ringAccessibilityLabel(for: card) == nil)
        }

        // MARK: - Where a card leads

        @Test("each card href opens its app page, a path without one opens nothing")
        func cardRoutes() {
            #expect(TodayMorningPresentation.route(href: "/insights/scores/sleep") == .insightsOverview)
            #expect(TodayMorningPresentation.route(href: "/insights/scores/readiness") == .insightsOverview)
            #expect(TodayMorningPresentation.route(href: "/insights/recovery") == .insights(slug: "recovery"))
            #expect(TodayMorningPresentation.route(href: "/insights") == .insightsOverview)
            #expect(TodayMorningPresentation.route(href: "/insights?tab=signals") == .insightsOverview)
            #expect(TodayMorningPresentation.route(href: "/insights/sleep") == .insights(slug: "sleep"))
            #expect(TodayMorningPresentation.route(href: "/settings/integrations") == .none)
            #expect(TodayMorningPresentation.route(href: "") == .none)
            #expect(TodayMorningPresentation.route(href: "/insightsfoo") == .none)
        }

        @Test("the night card is named for last night, a card of values for today")
        func cardTitles() throws {
            let morning = try Self.decode(Self.issueJSON)
            #expect(TodayMorningPresentation.title(for: morning.cards[0]) == String(localized: "Last night"))
            #expect(TodayMorningPresentation
                .title(for: Self.card(lines: ["Pulse: 92 today"])) == String(localized: "daily.morning.differentToday"))
        }

        // MARK: - To do today

        @Test("To do today keeps only the digest's medication and cycle facts")
        func toDoFactsKeepMedicationsAndCycle() throws {
            let digest = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: Data(Self.digestJSON.utf8))
            #expect(TodayMorningPresentation.toDoFacts(digest).map(\.kind) == ["medications", "cycle"])
        }

        // MARK: - Layout

        @Test("two cards stand side by side only from the side-by-side width on")
        func cardColumns() {
            let grid = TodayMorningPresentation.grid(.large)
            for width: CGFloat in [320, 375, 402, 440, 466, 540, 637, 669, 700] {
                #expect(grid.columns(width: width) == 1, "\(width)")
            }
            for width: CGFloat in [HLLayout.sideBySideMinimum, 744, 834, 1032, 1376] {
                #expect(grid.columns(width: width) == 2, "\(width)")
            }
            #expect(TodayMorningPresentation.grid(.accessibility3).columns(width: 1376) == 1)
        }

        // MARK: - Store and gate

        private func makeStore(offered: Bool) -> DailyDigestStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api))
            store.morningOffered = { offered }
            return store
        }

        private nonisolated static func respond(_ request: URLRequest, status: Int, body: String) -> (HTTPURLResponse, Data?) {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(body.utf8))
        }

        /// Serves the digest and, with `morningStatus`, the morning; counts
        /// the morning reads.
        private final class Server: @unchecked Sendable {
            var morningReads = 0
            var morningStatus = 200

            func handle(_ request: URLRequest) -> (HTTPURLResponse, Data?) {
                switch request.url?.path ?? "" {
                case DailyDigestRepository.morningPath:
                    morningReads += 1
                    let body = morningStatus == 200
                        ? #"{"data":\#(DailyMorningTests.issueJSON),"error":null}"#
                        : #"{"data":null,"error":"no"}"#
                    return DailyMorningTests.respond(request, status: morningStatus, body: body)
                default:
                    return DailyMorningTests.respond(request, status: 200, body: #"{"data":\#(DailyMorningTests.digestJSON),"error":null}"#)
                }
            }
        }

        @Test("against 1.49 (no daily.morning key) the morning is never asked and Home is the digest's read")
        func updatePathWithoutKey() async {
            // The keys a 1.49 server lists, remembered as the app remembers them.
            let stored = ServerFeatureKeys.joined(["day.dose-offset", "push.relay-operator-decision"])
            #expect(!ServerFeatureKeys.isOpen(.dailyMorning, in: stored))
            let server = Server()
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore(offered: ServerFeatureKeys.isOpen(.dailyMorning, in: stored))
            await store.load()

            #expect(server.morningReads == 0)
            #expect(store.morning == nil)
            if case let .data(digest) = store.presentation {
                #expect(digest.worthALook.count == 1)
            } else {
                Issue.record("expected the digest's own read")
            }
        }

        @Test("a 1.50 server lists the key and the remembered keys keep it")
        func keyIsRemembered() {
            let stored = ServerFeatureKeys.joined(["insights.chart-context", "daily.morning", "unknown.key"])
            #expect(ServerFeatureKeys.isOpen(.dailyMorning, in: stored))
            #expect(ServerFeatureKey(rawValue: "daily.morning") == .dailyMorning)
        }

        @Test("with the key the morning stands in the hero's place, with the digest's hints")
        func morningPresentsWithKey() async {
            let server = Server()
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore(offered: true)
            await store.load()

            #expect(server.morningReads == 1)
            if case let .morning(morning, digest) = store.presentation {
                #expect(morning.lead.keyToken == .vitalOutside)
                #expect(morning.cards.count == 2)
                // "To do today" carries the digest's rail among its rows.
                #expect(digest.rail.map(\.kind) == ["dose_window"])
            } else {
                Issue.record("expected the morning read")
            }
        }

        @Test("a refused or failed morning leaves the digest's read, a later failure keeps the last morning")
        func morningFailureFallsBack() async {
            let server = Server()
            server.morningStatus = 404
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore(offered: true)
            await store.load()
            if case .data = store.presentation {} else { Issue.record("expected the digest's read on 404") }

            server.morningStatus = 500
            await store.load()
            if case .data = store.presentation {} else { Issue.record("expected the digest's read on 500") }

            server.morningStatus = 200
            await store.load()
            if case .morning = store.presentation {} else { Issue.record("expected the morning") }

            // A background failure does not take the morning away again.
            server.morningStatus = 500
            await store.load()
            if case .morning = store.presentation {} else { Issue.record("expected the last good morning") }

            // The server stops offering the morning (rolled back to 1.49).
            store.morningOffered = { false }
            await store.load()
            if case .data = store.presentation {} else { Issue.record("expected the digest's read after the key went") }
            #expect(store.morning == nil)
        }

        @Test("logging out forgets the morning")
        func logoutClearsMorning() async {
            let server = Server()
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore(offered: true)
            await store.load()
            #expect(store.morning != nil)
            store.clearOnLogout()
            #expect(store.morning == nil)
        }

        /// A digest with a rail item and facts of every kind.
        nonisolated static let digestJSON = #"""
        {
          "generatedAt": "2026-11-26T07:00:00Z",
          "phase": "final",
          "sleepPending": false,
          "score": { "value": 78, "band": "green", "delta": 1 },
          "line": "A calm day.",
          "worthALook": [
            { "kind": "dose_window", "title": "Medication due", "body": "Lisinopril is due today.", "status": "warning",
              "actions": [{ "labelKey": "daily.action.logDose", "intent": "dose.log", "href": "/medications" }],
              "moduleKey": "medications" }
          ],
          "today": [
            { "kind": "sleep", "label": "Sleep", "value": "7 h 20 min, close to your usual", "href": "/insights/sleep" },
            { "kind": "medications", "label": "Medications", "value": "1 of 2 taken", "href": "/medications", "moduleKey": "medications" },
            { "kind": "vitals", "label": "Vitals", "value": "3 in range", "href": "/insights" },
            { "kind": "cycle", "label": "Cycle", "value": "Day 12", "href": "/cycle", "moduleKey": "cycle" }
          ]
        }
        """#
    }

    /// A morning ring that rests on an earlier day is spoken "not from
    /// today"; a fresh ring without a number is not.
    @MainActor
    @Suite("Server 1.50: the morning ring that is not from today")
    struct DailyMorningNotTodayTests {
        private struct Envelope: Decodable {
            let data: DailyMorning
        }

        @Test("the card names its score once, with 'not from today' where the band word would stand")
        func staleCardIsSpokenNotFromToday() throws {
            let json = #"{"data":\#(DailyMorningTests.issueJSON),"error":null}"#
            let today = try JSONDecoder.hlDefault.decode(Envelope.self, from: Data(json.utf8)).data.cards[1]
            #expect(try TodayMorningPresentation.ringTone(#require(today.ring)) == .notToday)
            let name = String(localized: "Readiness")
            let label = TodayMorningPresentation.accessibilityLabel(for: today)
            #expect(label.hasPrefix("\(name), \(String(localized: "insights.derived.scoreRing.notToday")). "))
            #expect(label.components(separatedBy: name).count == 2)
        }

        @Test("a fresh ring without a number is empty and says nothing about today")
        func freshRingWithoutNumberIsEmpty() {
            let blank = DailyMorning.Ring(score: nil, band: nil, fresh: true, asOfDay: "2026-11-26")
            #expect(TodayMorningPresentation.ringTone(blank) == .empty)
            #expect(HLScoreRingLockup
                .spokenLabel("Readiness", tone: TodayMorningPresentation.ringTone(blank), isLoad: false) == "Readiness")
        }
    }

#endif
