import Foundation

// swiftlint:disable force_unwrapping
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// M1 and M2 (bughunt 6): the briefing is read through the read-only
/// `GET /api/insights/generate`, a warming server is asked again a bounded
/// number of times, generating is an explicit request, the empty state says
/// what happened (#1499), and a day change or an aged read renews it.
@Suite("Daily briefing read (M1, M2)", .serialized, .mockURLSession)
@MainActor
struct DailyBriefingReadTests {
    private nonisolated static let path = "/api/insights/generate"

    // MARK: - M1

    @Test("load reads with GET and never runs the generating POST")
    func loadUsesGet() async {
        nonisolated(unsafe) var methods: [String] = []
        MockURLProtocol.install { req in
            if req.targets(Self.path) { methods.append(req.httpMethod ?? "") }
            return Self.ok(req, Self.read(briefing: true))
        }
        let store = makeStore()
        await store.load()
        await store.load(force: true)
        #expect(!methods.isEmpty)
        #expect(methods.allSatisfy { $0 == "GET" })
        #expect(store.briefing?.paragraph == "Heute ruhig.")
    }

    @Test("a warming server is asked again until the briefing lands")
    func pollsWhileRevalidating() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            guard req.targets(Self.path) else { return Self.ok(req, "{}") }
            reads += 1
            return Self.ok(req, reads < 3 ? Self.read(briefing: false, revalidating: true) : Self.read(briefing: true))
        }
        let store = makeStore()
        await store.load()
        #expect(store.emptyState == .preparing)
        await store.awaitRevalidation()
        #expect(reads == 3)
        #expect(store.briefing?.paragraph == "Heute ruhig.")
        #expect(store.emptyState == nil)
    }

    @Test("the re-reads stop once no briefing surface is on screen (#204)")
    func pollingStopsOffScreen() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(req, Self.read(briefing: false, revalidating: true))
        }
        let store = makeStore()
        store.surfaceDisappeared()
        await store.load()
        await store.awaitRevalidation()
        #expect(reads == 1, "a warm-up was followed with no surface on screen")
        // The surface comes back: the warm-up is followed again.
        store.surfaceAppeared()
        await store.awaitRevalidation()
        #expect(reads == 1 + store.revalidationDelays.count)
    }

    @Test("the re-reads stop after the bounded schedule")
    func pollingIsBounded() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(req, Self.read(briefing: false, revalidating: true))
        }
        let store = makeStore()
        await store.load()
        await store.awaitRevalidation()
        #expect(reads == 1 + store.revalidationDelays.count)
    }

    @Test(
        "the empty state says what happened (#1499)",
        arguments: [
            (
                #"{"insights":null,"revalidating":false,"generationFailed":true,"generationFailureClass":"timeout"}"#,
                DailyBriefingEmptyState?.some(.failed(failureClass: "timeout"))
            ),
            (
                #"{"insights":null,"revalidating":false,"briefingOmittedReason":"ungrounded"}"#,
                .some(.withheld)
            ),
            (#"{"insights":null,"revalidating":false,"hasProvider":true}"#, .some(DailyBriefingEmptyState.none)),
            (#"{"insights":null,"revalidating":false,"hasProvider":false}"#, nil),
            // A briefing block without a paragraph is no briefing (N1 keeps
            // the rest of the answer), so the empty state shows.
            (
                #"{"insights":{"summary":null,"dailyBriefing":{"keyFindings":[]}},"revalidating":false}"#,
                .some(DailyBriefingEmptyState.none)
            )
        ]
    )
    func emptyStates(body: String, expected: DailyBriefingEmptyState?) async {
        MockURLProtocol.install { req in Self.ok(req, body) }
        let store = makeStore()
        await store.load()
        #expect(store.emptyState == expected)
        #expect(store.paragraphContent == nil)
    }

    // MARK: - HealthLog#1499: one rule for "the card can show it"

    @Test("a summary-only read is shown and settled: no second read, no re-reads")
    func summaryOnlyIsSettled() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(req, #"{"insights":{"summary":"Kurz gesagt.","dailyBriefing":null},"revalidating":true,"hasProvider":true}"#)
        }
        let store = makeStore()
        await store.load()
        await store.awaitRevalidation()
        #expect(reads == 1, "a read the card shows was asked again \(reads - 1) times")
        #expect(store.paragraphContent == "Kurz gesagt.")
        #expect(store.emptyState == nil)
    }

    @Test("a broken block while the server warms: the bounded re-reads, then the empty state")
    func brokenBlockEndsInTheEmptyState() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(
                req,
                #"{"insights":{"summary":"  ","dailyBriefing":{"paragraph":" ","keyFindings":[]}},"revalidating":true,"hasProvider":true}"#
            )
        }
        let store = makeStore()
        await store.load()
        #expect(store.emptyState == .preparing)
        await store.awaitRevalidation()
        #expect(reads == 1 + store.revalidationDelays.count)
        #expect(store.paragraphContent == nil, "blank text is nothing the card can show")
        #expect(store.emptyState == DailyBriefingEmptyState.none, "after the budget the empty state offers generating")
        // A surface coming back does not start the schedule again.
        store.surfaceDisappeared()
        store.surfaceAppeared()
        await store.awaitRevalidation()
        #expect(reads == 1 + store.revalidationDelays.count)
    }

    @Test("a withheld briefing is today's answer: said, not asked for again")
    func withheldIsNotAskedAgain() async throws {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(req, #"{"insights":null,"revalidating":false,"hasProvider":true,"briefingOmittedReason":"ungrounded"}"#)
        }
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: StubReach())
        let store = makeStore(swr: swr)
        await store.load()
        await store.awaitRevalidation()
        // The write-through lands on a detached task.
        await swr.drainPendingWrites()
        await store.load()
        await store.awaitRevalidation()
        #expect(reads == 1)
        #expect(store.emptyState == .withheld)
    }

    @Test("the card rule and the cache: a read the card cannot show stands five minutes, the rest the day")
    func renderableRuleAndCacheWindow() {
        let key = CacheKey.dailyBriefing(day: "2026-11-26")
        let now = Date()
        let aged = now.addingTimeInterval(-6 * 60)
        let shown = DailyBriefingRead(insights: AIInsightResponse(summary: "S"))
        let blank = DailyBriefingRead(insights: AIInsightResponse(dailyBriefing: DailyBriefing(paragraph: " ")), revalidating: true)
        let withheld = DailyBriefingRead(insights: nil, briefingOmittedReason: "ungrounded")
        #expect(shown.isRenderable && !blank.isRenderable && !withheld.isRenderable)
        #expect(!Cached(value: shown, updatedAt: aged).isStale(per: key, now: now))
        #expect(Cached(value: blank, updatedAt: aged).isStale(per: key, now: now))
        #expect(!Cached(value: withheld, updatedAt: aged).isStale(per: key, now: now))
        #expect(blank.awaitsBriefing && !withheld.awaitsBriefing && !shown.awaitsBriefing)
        #expect(DailyBriefingRead.renderableText(briefing: DailyBriefing(paragraph: "\n"), summary: "Kurz.") == "Kurz.")
    }

    @Test("generating is the explicit POST, with force")
    func generateIsExplicit() async {
        nonisolated(unsafe) var posts = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path, method: "POST") {
                posts += 1
                return Self.ok(req, #"{"insights":{"summary":null,"dailyBriefing":{"paragraph":"Neu."}},"cached":false}"#)
            }
            return Self.ok(req, Self.read(briefing: false))
        }
        let store = makeStore()
        await store.load()
        #expect(posts == 0)
        #expect(store.emptyState == DailyBriefingEmptyState.none)
        await store.refresh()
        #expect(posts == 1)
        #expect(store.briefing?.paragraph == "Neu.")
    }

    @Test("update path: a briefing cached by the previous build still decodes")
    func previousCacheRowDecodes() throws {
        // The SWR row used to hold the bare generate payload.
        let old = Data(#"{"summary":"S","recommendations":[],"citations":[],"warnings":[],"dailyBriefing":{"paragraph":"Alt."}}"#.utf8)
        let read = try JSONDecoder.hlDefault.decode(DailyBriefingRead.self, from: old)
        #expect(read.insights?.dailyBriefing?.paragraph == "Alt.")
        #expect(read.revalidating == false)
        // And the new row round-trips with its signals.
        let fresh = DailyBriefingRead(insights: nil, revalidating: true, hasProvider: true)
        let again = try JSONDecoder.hlDefault.decode(DailyBriefingRead.self, from: JSONEncoder().encode(fresh))
        #expect(again == fresh)
    }

    // MARK: - M2

    @Test("a fresh read is not repeated, an aged one and a new profile day are")
    func refreshIfStaleFollowsAgeAndDay() async {
        nonisolated(unsafe) var reads = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { reads += 1 }
            return Self.ok(req, Self.read(briefing: true))
        }
        let clock = StalenessClock(Date(timeIntervalSince1970: 1_790_000_000))
        let store = makeStore()
        store.now = { clock.value }
        store.profileTimeZoneProvider = { TimeZone(identifier: "Europe/Berlin")! }

        await store.refreshIfStale()
        #expect(reads == 1)
        clock.value += 60
        await store.refreshIfStale()
        #expect(reads == 1, "a one-minute-old read is still current")
        clock.value += 20 * 60
        await store.refreshIfStale()
        #expect(reads == 2, "an aged read is renewed")
        clock.value += 24 * 60 * 60
        await store.refreshIfStale(minimumInterval: .infinity)
        #expect(reads == 3, "a new profile day is renewed whatever the age")
    }

    // MARK: - The end of the account

    /// A generation runs for minutes. Signed out meanwhile, its answer put the
    /// briefing of the account before into the cleared store, where the next
    /// account read it.
    @Test("an answer that comes after the clear writes nothing", arguments: [false, true])
    func lateAnswerAfterTheClear(generating: Bool) async {
        let answer = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var asked = 0
        MockURLProtocol.install { req in
            guard req.targets(Self.path) else { return Self.ok(req, "{}") }
            asked += 1
            if asked == 1 { _ = answer.wait(timeout: .now() + 20) }
            return Self.ok(req, Self.read(briefing: true))
        }
        let store = makeStore()
        let late = Task { generating ? await store.refresh() : await store.load() }
        await waitUntil { asked == 1 }
        store.clearOnLogout()
        #expect(!store.isLoading)
        #expect(!store.isGenerating)
        answer.signal()
        await late.value

        #expect(store.response == nil, "the briefing of the account before is back")
        #expect(store.read == nil)
        #expect(store.error == nil)
        #expect(store.lastUpdatedAt == nil)

        // The next account asks itself and gets its own.
        await store.refreshIfStale()
        #expect(asked == 2, "the late answer counted as a fresh read")
        #expect(store.briefing?.paragraph == "Heute ruhig.")
    }

    @Test("a snapshot that comes after the clear stays out")
    func lateSnapshotAfterTheClear() async throws {
        nonisolated(unsafe) var asked = 0
        MockURLProtocol.install { req in
            if req.targets(Self.path) { asked += 1 }
            return Self.ok(req, Self.read(briefing: true))
        }
        let slot = try JSONDecoder().decode(
            DashboardSnapshotBriefing.self,
            from: Data(#"{"briefing":null,"briefingState":"no-provider","briefingStale":false}"#.utf8)
        )
        let (answered, answer) = AsyncStream<Void>.makeStream()
        nonisolated(unsafe) var snapshotAsked = false
        let store = makeStore()
        store.snapshotFetch = {
            snapshotAsked = true
            for await _ in answered {}
            return slot
        }
        let late = Task { await store.load() }
        await waitUntil { snapshotAsked }
        store.clearOnLogout()
        answer.finish()
        await late.value
        #expect(store.snapshotBriefing == nil)
        #expect(asked == 0, "the read behind the snapshot went out for nobody")
    }

    /// Ten seconds at the most, so a missing request fails instead of hanging.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 2000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    // MARK: - Helpers

    private final class StubReach: ReachabilityProviding, @unchecked Sendable {
        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { c in c.yield(true)
                c.finish()
            } }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }

        func confirmedReachable() async -> Bool {
            true
        }
    }

    private func makeStore(swr: SWRCoordinator? = nil) -> DailyBriefingStore {
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.4.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
        let store = DailyBriefingStore(repo: InsightsRepository(api: api), swr: swr)
        store.sleep = { _ in }
        // The re-reads run only while a briefing surface is on screen.
        store.surfaceAppeared()
        return store
    }

    private nonisolated static func read(briefing: Bool, revalidating: Bool = false) -> String {
        let insights = briefing
            ? #"{"summary":null,"dailyBriefing":{"paragraph":"Heute ruhig.","keyFindings":[]}}"#
            : "null"
        return #"{"insights":\#(insights),"cached":\#(briefing),"revalidating":\#(revalidating),"hasProvider":true,"generationFailed":false}"#
    }

    private nonisolated static func ok(_ req: URLRequest, _ json: String) -> (HTTPURLResponse, Data?) {
        (
            HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
            Data("{\"data\":\(json)}".utf8)
        )
    }
}

/// A settable clock for the staleness checks.
private final class StalenessClock: @unchecked Sendable {
    var value: Date
    init(_ value: Date) {
        self.value = value
    }
}
