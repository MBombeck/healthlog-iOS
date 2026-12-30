import Foundation
@testable import HealthLog
import SwiftUI
import Testing

// swiftlint:disable force_unwrapping

/// The search over the record (#289): the wire contract of
/// `POST /api/search`, where every hit opens, what the store asks and when,
/// and that nothing of one account outlives it.
@Suite("Record search", .serialized, .mockURLSession)
@MainActor
struct RecordSearchTests {
    /// A server 1.50 answer as `searchRecords` builds it: marks counted in
    /// UTF-16 units, a title behind an emoji, a note without a title, a hit
    /// without an id, one that opens nowhere, and a kind of a later server.
    nonisolated static let answerJSON = #"""
    {"data":{"groups":[
      {"kind":"visit","more":true,"hits":[
        {"id":"visit:enc_1","kind":"visit","title":{"text":"MRT Schulter","marks":[[4,12]]},
         "context":[{"text":"Facharzt","marks":[]},{"text":"Dr. Weber","marks":[]}],
         "snippet":null,"day":"2026-03-03","path":"/checkups?visit=enc_1","source":null},
        {"kind":"visit","title":null,"context":[],"snippet":null,"day":null,"path":"/checkups","source":null}]},
      {"kind":"document","more":false,"hits":[
        {"id":"document:doc_1","kind":"document","title":{"text":"🩻 Schulter links","marks":[[3,11]]},"context":[],
         "snippet":{"text":"…","marks":[]},"day":"2026-03-04","path":"/documents?doc=doc_1","source":null}]},
      {"kind":"note","more":false,"hits":[
        {"id":"moodNote:m1","kind":"note","title":null,"context":[],
         "snippet":{"text":"Nach dem Aufstehen hat heute wieder die Schulter gezogen","marks":[[40,48]]},
         "day":"2026-03-05","path":"/mood?from=2026-03-05&to=2026-03-05","source":"mood"}]},
      {"kind":"galaxy","more":false,"hits":[
        {"id":"galaxy:g1","kind":"galaxy","title":{"text":"Schulter","marks":[]},"context":[],"snippet":null,
         "day":null,"path":"/galaxy/g1","source":null}]},
      {"kind":"future","more":false,"hits":[
        {"id":"future:f1","kind":"future","title":{"text":"Schulter","marks":[]},"context":[],"snippet":null,
         "day":null,"path":"/seizures?event=f1","source":null}]}
    ],"truncated":false},"error":null}
    """#

    private static func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func makeStore() -> RecordSearchStore {
        RecordSearchStore(repository: RecordSearchRepository(api: makeAPI()), wait: { _ in try Task.checkCancellation() })
    }

    private static func answer(_ status: Int = 200, _ body: String = answerJSON) {
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private static func decoded() async throws -> RecordSearchAnswer {
        answer()
        return try await RecordSearchRepository(api: makeAPI()).search("schulter", limit: 5)
    }

    // MARK: - Wire contract

    @Test("the words travel in the body of a POST, never in the address")
    func requestShape() async throws {
        nonisolated(unsafe) var seen: URLRequest?
        MockURLProtocol.install { req in
            seen = req
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.answerJSON.utf8))
        }
        _ = try await RecordSearchRepository(api: Self.makeAPI()).search("Schulter", limit: 5)
        let request = try #require(seen)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/api/search")
        #expect(request.url?.query == nil)
        let body = try #require(SharingWire.bodyBytes(of: request))
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["q"] as? String == "Schulter")
        #expect(json["limit"] as? Int == 5)
        #expect(json.count == 2)
    }

    @Test("a hit without id or without a page is left out, a later kind with a known page stays")
    func decodesLeniently() async throws {
        let answer = try await Self.decoded()
        #expect(answer.groups.map(\.kind.rawValue) == ["visit", "document", "note", "future"])
        #expect(answer.groups.map(\.hits.count) == [1, 1, 1, 1])
        #expect(answer.groups[0].hasMore)
        #expect(!answer.isTruncated)
        #expect(answer.groups[3].hits[0].page == .area(.seizures))
    }

    @Test("marks count in UTF-16 units and stand on the word behind an emoji")
    func marks() async throws {
        let title = try #require(try await Self.decoded().groups[1].hits[0].title)
        let marked = title.emphasised.runs
            .filter { $0.inlinePresentationIntent == .stronglyEmphasized }
            .map { String(title.emphasised[$0.range].characters) }
        #expect(marked == ["Schulter"])
        #expect(RecordSearchText(text: "abc", marks: [2 ..< 9, 1 ..< 1]).marks.isEmpty)
    }

    @Test("a passage starts at a word shortly before its match")
    func passageStart() async throws {
        let snippet = try #require(try await Self.decoded().groups[2].hits[0].snippet)
        let near = snippet.startingNearMatch()
        #expect(near.text == "…wieder die Schulter gezogen")
        #expect(near.marks == [12 ..< 20])
        let early = RecordSearchText(text: "Schulter links", marks: [0 ..< 8])
        #expect(early.startingNearMatch() == early)
    }

    @Test("the query is trimmed and within the server's length", arguments: [
        ("", nil), (" a ", nil), ("  Knie ", "Knie"), (String(repeating: "x", count: 140), String(repeating: "x", count: 100))
    ])
    func wireQuery(typed: String, sent: String?) {
        #expect(RecordSearchRepository.wireQuery(typed) == sent)
    }

    // MARK: - Where a hit opens

    @Test("every path the server builds opens its own page", arguments: [
        ("/checkups?visit=a1", RecordSearchPage.record(RelatedLink(kind: .encounter, recordID: "a1", label: "T", date: nil))),
        ("/illness/a1", .record(RelatedLink(kind: .conditionEpisode, recordID: "a1", label: "T", date: nil))),
        ("/documents?doc=a1", .record(RelatedLink(kind: .document, recordID: "a1", label: "T", date: nil))),
        ("/vaccinations?dose=a1", .record(RelatedLink(kind: .vaccination, recordID: "a1", label: "T", date: nil))),
        ("/medications/a1", .record(RelatedLink(kind: .medication, recordID: "a1", label: "T", date: nil))),
        ("/labs/a1", .labMarker(id: "a1", name: "T")),
        ("/labs?analyte=LDL%20%2F%20HDL", .labMarker(id: nil, name: "LDL / HDL")),
        ("/imaging?exam=a1", .imagingExam(id: "a1")),
        ("/insights/workouts/a1", .workout(id: "a1")),
        ("/illness?symptom=a1", .area(.illness)),
        ("/illness?day=2026-03-03", .area(.illness)),
        ("/measurements?day=2026-03-03", .area(.measurements)),
        ("/mood?from=2026-03-03&to=2026-03-03", .moodHistory)
    ])
    func pages(path: String, page: RecordSearchPage) {
        #expect(RecordSearchPage(path: path, title: "T") == page)
    }

    @Test("an address that is not a page of the app opens nothing", arguments: [
        "https://example.com/illness/a1", "//example.com", "/", "/admin", "/medications/a%2F..%2Fb", ""
    ])
    func foreignPaths(path: String) {
        #expect(RecordSearchPage(path: path, title: "T") == nil)
    }

    @Test("a hit from the sidebar opens in its own place; without one it opens on More")
    func sidebarOpening() {
        let router = AppRouter()
        router.applyShellLayout(ShellLayout(sizeClass: .regular, enabledSections: Set(SidebarDestination.allCases), search: true))
        router.openSearchPage(.record(RelatedLink(kind: .encounter, recordID: "a1", label: "T", date: nil)))
        #expect(router.selectedTab == .section(.visits))
        #expect(router.sectionPath(.visits).count == 1)

        router.openSearchPage(.area(.illness))
        #expect(router.selectedTab == .section(.illness))
        #expect(router.sectionPath(.illness).isEmpty)

        router.openSearchPage(.record(RelatedLink(kind: .medication, recordID: "a1", label: "T", date: nil)))
        #expect(router.selectedTab == .meds)
        #expect(router.medsPath.count == 1)

        router.openSearchPage(.moodHistory)
        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 1)
    }

    @Test("Cmd-F: the sidebar's field in a wide window, the page on the phone, nothing while it is not offered")
    func searchRequest() {
        let router = AppRouter()
        router.requestSearch()
        #expect(router.selectedTab == .home)

        router.applyShellLayout(ShellLayout(sizeClass: .compact, enabledSections: [], search: true))
        router.requestSearch()
        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 1)
        #expect(!router.isSidebarSearchPresented)

        router.applyShellLayout(ShellLayout(sizeClass: .regular, enabledSections: [], search: true))
        router.requestSearch()
        #expect(router.isSidebarSearchPresented)
        router.resetNavigationForSignOut()
        #expect(!router.isSidebarSearchPresented)
    }

    // MARK: - Availability

    @Test("not on a server before the route, not after a refusal, not on a record shared in parts")
    func availability() throws {
        func isAvailable(_ version: String?, active: AccountAccessEntry? = nil, refused: Bool = false) -> Bool {
            RecordSearchAvailability.isAvailable(serverVersion: version, active: active, isRefused: refused)
        }
        #expect(isAvailable("1.42.2"))
        #expect(isAvailable(nil))
        #expect(!isAvailable("1.41.9"))
        #expect(!isAvailable("1.50.0", refused: true))
        #expect(try isAvailable("1.50.0", active: Self.sharedRecord("null")))
        #expect(try !isAvailable("1.50.0", active: Self.sharedRecord(#"["labs"]"#)))
    }

    /// A record shared to read, as a whole (`null`) or in parts.
    static func sharedRecord(_ sections: String) throws -> AccountAccessEntry {
        try JSONDecoder.hlDefault.decode(AccountAccessEntry.self, from: Data("""
        {"accountId":"a","username":"u","access":"read","level":"read","recordKind":"shared","sections":\(sections),"canWrite":false}
        """.utf8))
    }

    @Test("a record shared as a whole to read is searched under its own name, one shared in parts is not asked")
    func sharedRecordRoute() async throws {
        #expect(APIClient.recordRoute(for: "/api/search", method: .post) == .wholeRecordQuery)
        #expect(APIClient.recordRoute(for: "/api/search", method: .get) == .unclassified)
        nonisolated(unsafe) var accounts: [String?] = []
        MockURLProtocol.install { req in
            accounts.append(req.value(forHTTPHeaderField: "X-HealthLog-Account"))
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.answerJSON.utf8))
        }
        let api = Self.makeAPI()
        let repository = RecordSearchRepository(api: api)
        try await api.selectAccount(Self.sharedRecord("null"))
        _ = try await repository.search("schulter", limit: 5)
        #expect(accounts == ["a"])
        try await api.selectAccount(Self.sharedRecord(#"["labs"]"#))
        await #expect(throws: HLError.self) { _ = try await repository.search("schulter", limit: 5) }
        #expect(accounts == ["a"])
    }

    // MARK: - Store

    @Test("typing asks once it pauses; a cleared field is idle again")
    func asks() async {
        Self.answer()
        let store = Self.makeStore()
        store.query = "s"
        #expect(store.phase == .idle)
        store.query = "schulter"
        #expect(store.phase == .searching)
        await store.task?.value
        guard case let .loaded(answer) = store.phase else {
            Issue.record("no answer: \(store.phase)")
            return
        }
        #expect(answer.groups.count == 4)
        // The hits stand in while the next word is on its way.
        store.query = "schulter links"
        #expect(store.phase == .loaded(answer))
        #expect(store.showsEarlierWord)
        store.query = ""
        #expect(store.phase == .idle)
        #expect(!store.isRefreshing)
    }

    @Test("Load more asks for the most the server gives, once")
    func showsMore() async throws {
        nonisolated(unsafe) var limits: [Int] = []
        MockURLProtocol.install { req in
            let body = SharingWire.bodyBytes(of: req).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            limits.append(body?["limit"] as? Int ?? 0)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.answerJSON.utf8))
        }
        let store = Self.makeStore()
        store.query = "schulter"
        await store.task?.value
        guard case let .loaded(answer) = store.phase else { return }
        let visits = try #require(answer.groups.first)
        #expect(store.canShowMore(of: visits))
        #expect(!store.isCutShort(answer))
        store.showMore(of: visits)
        #expect(store.isLoadingMore(of: visits))
        await store.task?.value
        #expect(limits == [5, 20])
        #expect(!store.canShowMore(of: visits))
        // The server still has more than it gives: a more exact word helps.
        #expect(store.isCutShort(answer))
    }

    @Test("a refusal takes the search away; another failure can be tried again", arguments: [404, 403, 500])
    func failures(status: Int) async {
        Self.answer(status, #"{"data":null,"error":"x"}"#)
        let store = Self.makeStore()
        store.query = "schulter"
        await store.task?.value
        #expect(store.phase == .failed)
        #expect(store.isRefused == (status != 500))
        Self.answer()
        store.retry()
        await store.task?.value
        #expect(store.phase != .failed)
    }

    @Test("a held back search waits as long as the server says, at most a minute")
    func heldBack() {
        #expect(RecordSearchStore.delayBeforeRetry(HLError.rateLimited(retryAfter: 12)) == .seconds(12))
        #expect(RecordSearchStore.delayBeforeRetry(HLError.rateLimited(retryAfter: 600)) == .seconds(60))
        #expect(RecordSearchStore.delayBeforeRetry(HLError.server(status: 409, code: nil, message: "")) == .seconds(1))
        #expect(RecordSearchStore.delayBeforeRetry(HLError.server(status: 500, code: nil, message: "")) == nil)
    }

    @Test("sign-out takes the words and the hits away")
    func clearedOnLogout() async {
        Self.answer()
        let store = Self.makeStore()
        store.query = "schulter"
        await store.task?.value
        #expect(store.phase != .idle)
        store.clearOnLogout()
        #expect(store.query.isEmpty)
        #expect(store.phase == .idle)
        #expect(store.answered == nil)
        #expect(store.expanded.isEmpty)
        #expect(!store.isRefused)
    }

    // MARK: - Wording

    @Test("a hit names itself; a note says what it was written on; the passage stands only where nothing else shows the word")
    func wording() async throws {
        let answer = try await Self.decoded()
        let visit = try #require(RecordSearchWording.detail(of: answer.groups[0].hits[0]))
        let day = try #require(RelatedRecordFormat.date("2026-03-03"))
        #expect(String(visit.characters) == "\(day), Facharzt, Dr. Weber")
        let note = try #require(RecordSearchWording.detail(of: answer.groups[2].hits[0]))
        #expect(String(note.characters).hasSuffix("…wieder die Schulter gezogen"))
        #expect(RecordSearchWording.title(of: answer.groups[2].hits[0]) == Text("Mood"))
    }

    @Test("every kind the server names today has a name and a symbol of its own")
    func namedKinds() {
        let kinds = ["visit", "condition", "document", "vaccination", "lab", "imaging", "medication", "symptom", "workout", "note"]
            .map(RecordSearchKind.init(rawValue:))
        #expect(kinds.allSatisfy(RecordSearchWording.isNamed))
        #expect(Set(kinds.map(RecordSearchWording.symbol(of:))).count == kinds.count)
        #expect(!RecordSearchWording.isNamed(RecordSearchKind(rawValue: "future")))
    }
}

// swiftlint:enable force_unwrapping
