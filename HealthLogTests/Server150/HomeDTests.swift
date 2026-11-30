// App-target symbols (APIClient, stores, the Home views) aren't in the SPM
// library; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing

    // swiftlint:disable force_unwrapping

    /// **Server 1.50.0 (#203, server PR #1622, merged at 8b1bba9d2)**:
    /// the ask card and the score row at the top of Home. `asks` on `GET
    /// /api/daily/digest` against `DailyAsk` in `docs/api/openapi.yaml`,
    /// `scores` on `GET /api/daily/morning`, the gate on `daily.asks`, every
    /// action kind of `ask-intents.ts` with its route, and the row that
    /// leaves at once and comes back when its write fails.
    @MainActor
    @Suite("Server 1.50: ask card and score row on Home", .serialized, .mockURLSession)
    struct HomeDTests {
        private typealias Fx = HomeDFixtures

        // MARK: - Decoding

        @Test("asks decode as delivered: kind, tier, key, texts, two actions, the link")
        func decodesAsks() throws {
            let digest = try Fx.digest(asks: Fx.asksJSON)
            #expect(digest.asks.count == 5)
            let dose = digest.asks[0]
            #expect(dose.kindToken == .doseWindow)
            #expect(dose.tier == "safety")
            #expect(dose.itemKey == "dose_window:med-1:2026-11-27T07:00:00.000Z")
            #expect(dose.title == "Lisinopril is overdue")
            #expect(dose.body == "5 mg, planned for 08:00.")
            #expect(dose.subject == "Lisinopril")
            #expect(dose.actions.count == 2)
            #expect(dose.primaryAction?.intent == "dose.log")
            #expect(dose.secondaryAction?.intent == "dose.snooze:med-1")
            #expect(dose.learnMore == nil)

            let admin = try Fx.asks(Fx.adminAsksJSON)
            #expect(admin[0].kindToken == .pushRelay)
            #expect(admin[0].learnMore == .init(labelKey: "daily.action.learnMore", href: "https://docs.healthlog.dev/push-relay"))
            #expect(admin[1].kindToken == .serverSetup)
        }

        @Test("the order is the server's: nothing is sorted, folded or added from worthALook")
        func orderAsDelivered() throws {
            // Delivered against the tier order on purpose: the app keeps it.
            let shuffled = try Fx.asks(Fx.asksJSON).reversed()
            let json = try #require(String(data: JSONEncoder.hlDefault.encode(Array(shuffled)), encoding: .utf8))
            let digest = try Fx.digest(asks: json)
            #expect(digest.asks.map(\.kind) == ["sync_issue", "upcoming_visit", "preventive_care", "coach_checkin", "dose_window"])
            #expect(digest.worthALook.map(\.kind) == ["milestone"])
            #expect(TodayAsksPresentation.ids(digest.asks) == digest.asks.map(\.itemKey))
        }

        @Test("a digest without the field has no asks, and a malformed row is skipped")
        func tolerantAsks() throws {
            #expect(try Fx.digest(asks: nil).asks.isEmpty)
            #expect(try Fx.digest(asks: "null").asks.isEmpty)
            let mixed = #"""
            [ { "kind": "dose_window", "tier": "due", "title": "No key" },
              { "kind": "future_kind", "tier": "due", "itemKey": "future_kind:1", "title": "New", "body": null,
                "subject": null, "actions": [], "learnMore": null } ]
            """#
            let asks = try Fx.digest(asks: mixed).asks
            #expect(asks.map(\.itemKey) == ["future_kind:1"])
            #expect(asks[0].kindToken == nil)
        }

        @Test("asks survive the digest's round trip, so a pruned copy keeps them")
        func asksRoundTrip() throws {
            let digest = try Fx.digest(asks: Fx.asksJSON)
            let again = try JSONDecoder.hlDefault.decode(DailyDigest.self, from: JSONEncoder.hlDefault.encode(digest))
            #expect(again.asks == digest.asks)
        }

        @Test("scores decode: ring, line and href; null means no entry; an older morning has none")
        func decodesScores() throws {
            let morning = try Fx.morning()
            let sleep = try #require(morning.scores?.sleep)
            #expect(sleep.ring == .init(score: 64, band: "yellow", fresh: true, asOfDay: "2026-11-27"))
            #expect(sleep.line == "6 h 05 min asleep")
            #expect(sleep.href == "/insights/scores/sleep")
            let readiness = try #require(morning.scores?.readiness)
            #expect(readiness.ring.fresh == false)
            #expect(readiness.ring.shownScore == nil)

            let onlySleep = try Fx.morning(Fx.morningJSON.replacingOccurrences(
                of: #""readiness": { "ring": { "score": null, "band": null, "fresh": false, "asOfDay": "2026-11-24" },"#,
                with: #""readiness": null, "x": { "ring": {},"#
            ))
            #expect(onlySleep.scores?.sleep != nil)
            #expect(onlySleep.scores?.readiness == nil)

            #expect(try Fx.morning(DailyMorningTests.issueJSON).scores == nil)
        }

        // MARK: - With and without the key

        @Test("without daily.asks Home keeps its top block; with it the ask card and the score row stand")
        func gate() {
            // What a 1.49 server and a 1.50 server before PR #1622 list.
            let old = ServerFeatureKeys.joined(["day.dose-offset", "daily.morning", "insights.score-origin"])
            #expect(!TodayHomeD.isOn(featureKeys: old))
            #expect(!TodayHomeD.isOn(featureKeys: nil))
            #expect(!TodayHomeD.isOn(featureKeys: ""))
            let new = ServerFeatureKeys.joined(["daily.morning", "daily.asks"])
            #expect(TodayHomeD.isOn(featureKeys: new))
            // The key is one the app remembers from `/api/version`.
            #expect(ServerFeatureKey(rawValue: "daily.asks") == .dailyAsks)
        }

        @Test("update path: a store that held a 1.49 digest shows no asks and the same presentation")
        func updatePathWithoutAsks() async {
            let server = Server(digest: Fx.digestJSON(asks: nil))
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore(morningOffered: false)
            await store.load()
            #expect(store.shownAsks.isEmpty)
            #expect(store.heldAskKeys.isEmpty)
            if case let .data(digest) = store.presentation {
                #expect(digest.worthALook.count == 1)
            } else {
                Issue.record("expected the digest's own read")
            }
        }

        // MARK: - Every action kind and its route

        @Test("each action of the contract resolves to its route")
        func actionRoutes() throws {
            let asks = try Fx.asks(Fx.asksJSON) + Fx.asks(Fx.adminAsksJSON)
            func route(_ kind: DailyAsk.Kind, _ index: Int) throws -> TodayAskRoute {
                let ask = try #require(asks.first { $0.kindToken == kind })
                return TodayAskRoute.resolve(ask.actions[index])
            }
            // Dose: take through the intake sheet, later through the medication's snooze.
            #expect(try route(.doseWindow, 0) == .takeDose)
            #expect(try route(.doseWindow, 1) == .snoozeDose(medicationId: "med-1"))
            // Coach check-in: answered in the Coach.
            #expect(try route(.coachCheckin, 0) == .navigate(.coach))
            #expect(try route(.coachCheckin, 1) == .later(dismissKey: "ask-later:2026-11-27:coach_checkin:plan-7"))
            // Check-up: straight to doing it; a visit: Vorsorge with that visit.
            #expect(try route(.preventiveCare, 0) == .navigate(.checkupFrontDoor))
            #expect(try route(.preventiveCare, 1) == .later(dismissKey: "ask-later:2026-11-27:preventive_care:waist"))
            #expect(try route(.upcomingVisit, 0) == .navigate(.visit(id: "v-9")))
            #expect(try route(.upcomingVisit, 1) == .later(dismissKey: "ask-later:2026-11-27:upcoming_visit:v-9"))
            // Reconnect: the source's own page.
            let withings = try #require(IntegrationRoute(source: "withings"))
            #expect(try route(.syncIssue, 0) == .navigate(.integration(withings)))
            #expect(try route(.syncIssue, 1) == .later(dismissKey: "ask-later:2026-11-27:sync_issue:withings"))
            // The admin rows.
            #expect(try route(.pushRelay, 0) == .relayYes)
            #expect(try route(.pushRelay, 1) == .relayNo)
            #expect(try route(.serverSetup, 0) == .web(path: "/onboarding/server"))
            #expect(try route(.serverSetup, 1) == .noticeLater)
        }

        @Test("an unknown intent with no page does nothing; prefixes without a value are not actions")
        func unknownActions() {
            func route(_ intent: String, _ href: String? = nil) -> TodayAskRoute {
                TodayAskRoute.resolve(.init(labelKey: "daily.action.open", intent: intent, href: href))
            }
            #expect(route("future.intent") == .none)
            #expect(route("dose.snooze:") == .none)
            #expect(route("ask.later:") == .none)
            #expect(route("admin.setup.open") == .none)
            #expect(route("admin.setup.open", "https://elsewhere.example") == .none)
            #expect(route("future.intent", "/insights/weight") == .navigate(.insights(slug: "weight")))
        }

        @Test("every kind the app can set aside on the server has a later a swipe runs; the consent and the setup notice have none")
        func laterForEveryKind() throws {
            let asks = try Fx.asks(Fx.asksJSON) + Fx.asks(Fx.adminAsksJSON)
            let adminKinds: [DailyAsk.Kind?] = [.pushRelay, .serverSetup]
            for ask in asks where !adminKinds.contains(ask.kindToken) {
                let later = try #require(TodayAskRoute.laterAction(of: ask), "\(ask.kind) has no later")
                // The swipe runs the row's own second action, nothing of its own.
                #expect(later == ask.secondaryAction)
                #expect(TodayAskRoute.resolve(later).takesRowAway)
            }
            // A consent is answered, never put off; the setup notice's later is the admin page's.
            for ask in asks where adminKinds.contains(ask.kindToken) {
                #expect(TodayAskRoute.laterAction(of: ask) == nil, "\(ask.kind)")
            }
            // A row the server gave no later does not swipe either.
            let bare = DailyAsk(
                kind: "preventive_care", tier: "due", itemKey: "preventive_care:x", title: "T", body: nil,
                actions: [.init(labelKey: "daily.action.open", intent: "checkup.view", href: "/checkups")]
            )
            #expect(TodayAskRoute.laterAction(of: bare) == nil)
        }

        @Test("a safety ask says its state in the warning colour; every other tier stays quiet")
        func safetyTint() {
            let overdue = DailyAsk(
                kind: "medication_dose", tier: "safety", itemKey: "dose:x", title: "Lisinopril", body: "Überfällig",
                actions: [.init(labelKey: "daily.action.open", intent: "medication.view", href: "/medications")]
            )
            let due = DailyAsk(
                kind: "preventive_care", tier: "due", itemKey: "preventive_care:x", title: "T", body: "Fällig",
                actions: [.init(labelKey: "daily.action.open", intent: "checkup.view", href: "/checkups")]
            )
            #expect(TodayAsksPresentation.isSafety(overdue))
            #expect(!TodayAsksPresentation.isSafety(due))
        }

        @Test("only an answer takes the row away; opening something leaves it")
        func rowsThatLeave() {
            #expect(TodayAskRoute.snoozeDose(medicationId: "m").takesRowAway)
            #expect(TodayAskRoute.later(dismissKey: "k").takesRowAway)
            // The admin's answers are given on the server's admin page: nothing is hidden here.
            #expect(!TodayAskRoute.relayNo.takesRowAway)
            #expect(!TodayAskRoute.noticeLater.takesRowAway)
            #expect(TodayAskRoute.adminPath == "/admin")
            #expect(!TodayAskRoute.takeDose.takesRowAway)
            #expect(!TodayAskRoute.relayYes.takesRowAway)
            #expect(!TodayAskRoute.navigate(.coach).takesRowAway)
            #expect(!TodayAskRoute.web(path: "/onboarding/server").takesRowAway)
        }

        @Test("button labels are the web's short verbs, and an unknown key never shows raw")
        func labels() {
            for key in [
                "daily.action.logDose", "daily.action.later", "daily.action.open", "daily.action.reconnectShort",
                "daily.action.answer", "daily.action.setUp", "daily.action.learnMore",
                "admin.pushRelay.question.yes", "admin.pushRelay.question.no"
            ] {
                let label = TodayAsksPresentation.label(.init(labelKey: key, intent: "x", href: nil))
                #expect(label != key, "\(key) is missing from the catalog")
                #expect(!label.isEmpty)
            }
            let unknown = TodayAsksPresentation.label(.init(labelKey: "daily.action.future", intent: "x", href: nil))
            #expect(unknown != "daily.action.future")
        }

        @Test("a page of the server opens under the server's address, a whole address as it is, nothing else")
        func webPages() {
            let server = URL(string: "https://health.example.org")
            #expect(TodayAsksPresentation.webURL("/onboarding/server", server: server)?.absoluteString
                == "https://health.example.org/onboarding/server")
            #expect(TodayAsksPresentation.webURL(TodayAskRoute.adminPath, server: server)?.absoluteString
                == "https://health.example.org/admin")
            #expect(TodayAsksPresentation.webURL("https://docs.healthlog.dev/push-relay", server: server)?.absoluteString
                == "https://docs.healthlog.dev/push-relay")
            #expect(TodayAsksPresentation.webURL("/admin", server: nil) == nil)
            #expect(TodayAsksPresentation.webURL("javascript:alert(1)", server: server) == nil)
        }

        // MARK: - Later and snooze: optimistic, and back on a failure

        private func makeStore(morningOffered: Bool = false) -> DailyDigestStore {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
            let store = DailyDigestStore(repo: DailyDigestRepository(api: api))
            store.morningOffered = { morningOffered }
            return store
        }

        /// Serves the digest and records the dismiss calls. After a dismiss
        /// that went through, the digest no longer carries that ask.
        private final class Server: @unchecked Sendable {
            var digest: String
            var digestReads = 0
            var dismissStatus = 200
            var dismissedKeys: [String] = []
            var afterDismiss: String?

            init(digest: String) {
                self.digest = digest
            }

            func handle(_ request: URLRequest) -> (HTTPURLResponse, Data?) {
                let path = request.url?.path ?? ""
                if path == "/api/daily/digest/dismiss" {
                    if let json = try? JSONSerialization.jsonObject(with: Self.body(of: request)) as? [String: Any],
                       let key = json["itemKey"] as? String
                    {
                        dismissedKeys.append(key)
                    }
                    if dismissStatus == 200, let afterDismiss { digest = afterDismiss }
                    return Self.respond(request, status: dismissStatus, body: #"{"data":{"ok":true},"error":null}"#)
                }
                digestReads += 1
                return Self.respond(request, status: 200, body: #"{"data":\#(digest),"error":null}"#)
            }

            /// URLProtocol moves `httpBody` onto `httpBodyStream`; read either.
            static func body(of request: URLRequest) -> Data {
                if let body = request.httpBody { return body }
                guard let stream = request.httpBodyStream else { return Data() }
                stream.open()
                defer { stream.close() }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let read = stream.read(&buffer, maxLength: buffer.count)
                    if read <= 0 { break }
                    data.append(buffer, count: read)
                }
                return data
            }

            static func respond(_ request: URLRequest, status: Int, body: String) -> (HTTPURLResponse, Data?) {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: status,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(body.utf8))
            }
        }

        private static let checkupKey = "preventive_care:waist"
        private static let checkupLater = "ask-later:2026-11-27:preventive_care:waist"

        @Test("later posts POST /api/daily/digest/dismiss with the key as itemKey, then the digest is read again")
        func laterSucceeds() async throws {
            let all = try Fx.asks(Fx.asksJSON)
            let rest = try #require(String(
                data: JSONEncoder.hlDefault.encode(all.filter { $0.itemKey != Self.checkupKey }),
                encoding: .utf8
            ))
            let server = Server(digest: Fx.digestJSON(asks: Fx.asksJSON))
            server.afterDismiss = Fx.digestJSON(asks: rest)
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore()
            await store.load()
            #expect(store.shownAsks.count == 5)
            let readsBefore = server.digestReads

            let landed = await store.askLater(itemKey: Self.checkupKey, dismissKey: Self.checkupLater)
            #expect(landed)
            #expect(server.dismissedKeys == [Self.checkupLater])
            #expect(server.digestReads == readsBefore + 1)
            // The server's list stands, in its order, and nothing is held.
            #expect(store.shownAsks.map(\.kind) == ["dose_window", "coach_checkin", "upcoming_visit", "sync_issue"])
            #expect(store.heldAskKeys.isEmpty)
        }

        @Test("a failed later brings the row back in its place and reads nothing")
        func laterFails() async {
            let server = Server(digest: Fx.digestJSON(asks: Fx.asksJSON))
            server.dismissStatus = 500
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore()
            await store.load()
            let before = store.shownAsks.map(\.itemKey)
            let readsBefore = server.digestReads

            let landed = await store.askLater(itemKey: Self.checkupKey, dismissKey: Self.checkupLater)
            #expect(!landed)
            #expect(store.shownAsks.map(\.itemKey) == before)
            #expect(store.heldAskKeys.isEmpty)
            #expect(server.digestReads == readsBefore)
        }

        @Test("a snooze takes the dose row away while it is sent, and a failed one brings it back")
        func snooze() async throws {
            let doseKey = "dose_window:med-1:2026-11-27T07:00:00.000Z"
            let server = Server(digest: Fx.digestJSON(asks: Fx.asksJSON))
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore()
            await store.load()
            #expect(store.shownAsks.first?.itemKey == doseKey)

            // The medication's snooze failed (no open dose, or the write did).
            var shownWhileWriting: [String] = []
            let failed = await store.settleAsk(itemKey: doseKey) {
                shownWhileWriting = store.shownAsks.map(\.itemKey)
                return false
            }
            #expect(!failed)
            #expect(!shownWhileWriting.contains(doseKey))
            #expect(store.shownAsks.first?.itemKey == doseKey)

            // It went through: the server holds the row back from the next read on.
            let all = try Fx.asks(Fx.asksJSON)
            let rest = try #require(String(data: JSONEncoder.hlDefault.encode(Array(all.dropFirst())), encoding: .utf8))
            let landed = await store.settleAsk(itemKey: doseKey) {
                server.digest = Fx.digestJSON(asks: rest)
                return true
            }
            #expect(landed)
            #expect(store.shownAsks.map(\.kind) == ["coach_checkin", "preventive_care", "upcoming_visit", "sync_issue"])
            #expect(store.heldAskKeys.isEmpty)
        }

        @Test("after a write that went through, the list of the read after it stands and nothing stays held")
        func heldUntilAReadAfterTheWrite() async {
            // Nothing is hidden on the device alone: once the server was
            // told and read again, its list is what the card shows.
            let server = Server(digest: Fx.digestJSON(asks: Fx.asksJSON))
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore()
            await store.load()
            await store.settleAsk(itemKey: Self.checkupKey) { true }
            // That read started after the write, so the server's list stands again.
            #expect(store.heldAskKeys.isEmpty)
            #expect(store.shownAsks.count == 5)
        }

        @Test("an opened ask reads the digest again on the return, a plain return reads nothing")
        func reloadOnReturn() async {
            let server = Server(digest: Fx.digestJSON(asks: Fx.asksJSON))
            MockURLProtocol.install { server.handle($0) }
            let store = makeStore()
            await store.load()
            let reads = server.digestReads
            await store.reloadIfAskWasOpened()
            #expect(server.digestReads == reads)
            store.noteAskOpened()
            await store.reloadIfAskWasOpened()
            #expect(server.digestReads == reads + 1)
            await store.reloadIfAskWasOpened()
            #expect(server.digestReads == reads + 1)
        }
    }

    // swiftlint:enable force_unwrapping

#endif
