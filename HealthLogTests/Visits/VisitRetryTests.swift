import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// What a visit or an address book entry survives (#279): a list read
/// before something else was filed, an answer lost on the way, a second try
/// after a failed link, and a server that ignores `offset`.
@Suite("Visit edits and retries", .serialized, .mockURLSession)
@MainActor
struct VisitRetryTests {
    private nonisolated static let day = Date(timeIntervalSince1970: 1_800_000_000)

    /// One request as the server saw it.
    private struct Seen: Sendable {
        let line: String
        let key: String?
        let body: [String: String]
        let query: String?
    }

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Seen] = []

        func note(_ request: URLRequest) -> Int {
            let data = request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data()
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let entry = Seen(
                line: "\(request.httpMethod ?? "") \(request.url?.path ?? "")",
                key: request.value(forHTTPHeaderField: "Idempotency-Key"),
                body: object.mapValues { value in
                    (value as? [String])?.joined(separator: ",") ?? (value as? String) ?? "null"
                },
                query: request.url?.query
            )
            return lock.withLock {
                seen.append(entry)
                return seen.count
            }
        }

        var all: [Seen] {
            lock.withLock { seen }
        }

        private static func read(_ stream: InputStream) -> Data {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            return data
        }
    }

    /// Answers the requests in order; a `nil` answer is one lost on the way.
    /// The last answer stands for every request after it.
    private static func serve(_ answers: [(status: Int, data: String)?]) -> Log {
        let log = Log()
        MockURLProtocol.install { request in
            let number = log.note(request)
            // Cut off on the wire: the one transport failure that is not sent
            // again inside the request.
            guard let answer = answers[min(number, answers.count) - 1] else { throw URLError(.cancelled) }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":\#(answer.data),"error":null}"#.utf8))
        }
        return log
    }

    private static func api() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return APIClient(
            environment: env,
            keychain: InMemoryKeychain(),
            sessionConfiguration: .mock(),
            retryClock: APIRetryClock(now: { Date() }, sleep: { _ in })
        )
    }

    private static func visits(_ seeded: Visit? = nil) -> VisitsStore {
        let store = VisitsStore(repository: VisitsRepository(api: api()), now: { day }, writesAllowed: { true })
        store.seedForTesting(VisitList(past: seeded.map { [$0] } ?? []))
        return store
    }

    private nonisolated static func detail(labs: [String]) -> String {
        let targets = labs.map { #"{"id":"\#($0)","label":"\#($0)"}"# }.joined(separator: ",")
        return #"{"id":"a","occurredAt":"2027-01-15T08:00:00.000Z","status":"DONE","links":{"documents":[],"labResults":[\#(targets)],"conditions":[]}}"#
    }

    // MARK: - An edit starts from what the server has now

    @Test("a lab result filed since the list was read stays filed when another one is added")
    func editStartsFresh() async throws {
        let row = Visit(
            id: "a", occurredAt: Self.day.addingTimeInterval(-60), status: "DONE",
            links: VisitLinks(labResults: [.init(id: "A")])
        )
        let store = Self.visits(row)
        _ = Self.serve([(200, Self.detail(labs: ["A"])), (200, Self.detail(labs: ["A", "B"]))])
        #expect(await store.refresh(id: "a") == .read)
        #expect(store.visit(id: "a")?.links?.labResults.map(\.id) == ["A"])
        let opened = try #require(await store.fresh(id: "a"))
        var draft = VisitDraft(visit: opened)
        draft.labResultIds = VisitLinkFamily.toggling("C", isOn: true, in: draft.labResultIds)
        #expect(draft.patch(for: opened).labResultIds == ["A", "B", "C"])
    }

    @Test("a visit that cannot be read now is not opened from memory")
    func editNeedsTheServer() async {
        let store = Self.visits(Visit(id: "a", occurredAt: Self.day, links: VisitLinks()))
        _ = Self.serve([(200, Self.detail(labs: ["A"])), (409, "null")])
        #expect(await store.fresh(id: "a") != nil)
        #expect(await store.fresh(id: "a") == nil)
        #expect(store.visit(id: "a") != nil, "it stays in the list")
    }

    @Test("a lab result filed against a visit makes the list of visits be read again")
    func labResultRefreshesVisits() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: Online())
        let log = Log()
        MockURLProtocol.install { request in
            _ = log.note(request)
            let data = request.httpMethod == "POST"
                ? #"{"id":"l1","analyte":"CRP","takenAt":"2027-01-15T08:00:00.000Z"}"#
                : #"{"upcoming":[],"past":[]}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"data":\#(data),"error":null}"#.utf8))
        }
        let api = Self.api()
        let visits = VisitsRepository(api: api, swr: swr)
        let labs = try LabsRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr)
        func reads() -> Int {
            log.all.count { $0.line == "GET /api/encounters" }
        }
        _ = try await visits.list()
        await swr.drainPendingWrites()
        var body = LabResultCreate(biomarkerId: "crp", value: 1, unit: "mg/l", takenAt: "2027-01-15T08:00:00Z")
        try await labs.createLab(body, clientEntityId: "optimistic-test")
        _ = try await visits.list()
        #expect(reads() == 1, "a reading of its own leaves the visits alone")
        body.encounterId = "a"
        try await labs.createLab(body, clientEntityId: "optimistic-test")
        _ = try await visits.list()
        #expect(reads() == 2)
    }

    private struct Online: ReachabilityProviding {
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { continuation in
                    continuation.yield(true)
                    continuation.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }

    // MARK: - A second try

    @Test("a failed link leaves its sentence only until the second try lands")
    func linkErrorGoes() async throws {
        let store = Self.visits(Visit(id: "a", occurredAt: Self.day, status: "DONE"))
        _ = Self.serve([(422, "null"), (200, "{}")])
        #expect(await store.linkMedications(["m1"], removing: [], for: "a") == false)
        #expect(store.lastError == String(localized: "visits.linkFailed"))
        // The visit itself is saved by then: the patch is empty.
        let visit = try #require(store.visit(id: "a"))
        #expect(await store.update(visit, VisitPatch()) != nil)
        #expect(store.lastError == nil)
        #expect(await store.linkMedications(["m1"], removing: [], for: "a"))
        #expect(store.lastError == nil)
    }

    @Test("a lost answer and one more sentence: the first try goes out unchanged, the rest as an edit")
    func lostAnswer() async throws {
        let store = Self.visits()
        let created = #"{"id":"b","occurredAt":"2027-01-15T08:00:00.000Z","status":"DONE","kind":"OTHER","reason":"Husten"}"#
        let log = Self.serve([nil, (200, created)])
        let attempt = CreateAttempt<VisitCreate>()
        var draft = VisitDraft(at: Self.day)
        draft.reason = "Husten"
        draft.labResultIds = ["A"]
        let first = draft.createBody(now: Self.day)
        #expect(await store.create(first, attempt: attempt) == nil)
        #expect(store.lastError != nil)
        draft.reason = "Husten seit Montag"
        let second = draft.createBody(now: Self.day)
        let saved = try #require(await store.create(second, attempt: attempt))
        #expect(attempt.filed == first)
        let sent = log.all
        #expect(sent.map(\.line) == ["POST /api/encounters", "POST /api/encounters"])
        #expect(sent.map { $0.body["reason"] } == ["Husten", "Husten"])
        #expect(Set(sent.map(\.key)).count == 1, "the same body under the same key is filed once")
        let patch = draft.patch(for: saved)
        #expect(patch.reason == .set("Husten seit Montag"))
        #expect(patch.labResultIds == nil, "what was filed with the first try is known")
        #expect(store.all.map(\.id) == ["b"])
    }

    @Test("an address book entry whose answer was lost is added once")
    func lostEntry() async {
        let store = PractitionersStore(repository: PractitionersRepository(api: Self.api()), writesAllowed: { true })
        let log = Self.serve([nil, (200, #"{"id":"p1","name":"Dr. Weber"}"#)])
        let attempt = CreateAttempt<PractitionerWrite>()
        var body = PractitionerWrite()
        body.name = .set("Dr. Weber")
        _ = await store.create(body, attempt: attempt)
        var more = body
        more.phone = .set("0234 1")
        #expect(await store.create(more, attempt: attempt) == .saved(PractitionerEntry(id: "p1", name: "Dr. Weber")))
        #expect(attempt.filed == body)
        #expect(log.all.allSatisfy { $0.body["phone"] == nil })
        #expect(store.entries.map(\.id) == ["p1"])
    }

    // MARK: - The address book page by page

    private nonisolated static func page(from start: Int, count: Int) -> String {
        "[" + (start ..< start + count).map { #"{"id":"p\#($0)","name":"Name \#($0)"}"# }.joined(separator: ",") + "]"
    }

    @Test("a server that ignores offset sends its first page twice, and the reading ends")
    func pagesWithoutOffset() async throws {
        let log = Self.serve([(200, Self.page(from: 0, count: PractitionersRepository.pageLimit))])
        let entries = try await PractitionersRepository(api: Self.api()).list()
        #expect(entries.count == PractitionersRepository.pageLimit)
        #expect(log.all.count == 2)
    }

    @Test("a long address book is read to its end")
    func pagesWithOffset() async throws {
        let limit = PractitionersRepository.pageLimit
        let log = Self.serve([(200, Self.page(from: 0, count: limit)), (200, Self.page(from: limit, count: 3))])
        let entries = try await PractitionersRepository(api: Self.api()).list()
        #expect(entries.count == limit + 3)
        #expect(log.all.last?.query?.contains("offset=\(limit)") == true)
        #expect(log.all.count == 2)
    }
}

/// The rule behind every new record's retry, without a server.
@Suite("Create attempt")
@MainActor
struct CreateAttemptTests {
    /// What one save sent.
    private struct Try {
        var sent: [String] = []
        var keys: [String] = []
        var landed = false
    }

    /// Saves `body` once; `failure` is how a request goes wrong.
    private func send(
        _ body: String,
        _ attempt: CreateAttempt<String>,
        failing failure: @escaping (String) -> HLError? = { _ in nil }
    ) async -> Try {
        var out = Try()
        let answer: String? = try? await attempt.send(body) { body, key in
            out.sent.append(body)
            out.keys.append(key.raw)
            if let error = failure(body) { throw error }
            return body
        }
        out.landed = answer != nil
        return out
    }

    @Test("the same body goes out again under the same key")
    func sameBody() async {
        let attempt = CreateAttempt<String>()
        let first = await send("a", attempt) { _ in .network(.timeout) }
        let second = await send("a", attempt)
        #expect(second.sent == ["a"])
        #expect(first.keys == second.keys)
        #expect(attempt.filed == "a")
    }

    @Test("a refused body is settled: the next one goes out alone under a key of its own")
    func refused() async {
        let attempt = CreateAttempt<String>()
        let first = await send("a", attempt) { _ in .server(status: 422, code: nil, message: "") }
        let second = await send("b", attempt)
        #expect(second.sent == ["b"])
        #expect(first.keys != second.keys)
        #expect(attempt.filed == "b")
    }

    @Test("an earlier body the server now refuses was never filed: the new one follows at once")
    func earlierRefused() async {
        let attempt = CreateAttempt<String>()
        let first = await send("a", attempt) { _ in .network(.connectionLost) }
        let second = await send("b", attempt) { $0 == "a" ? .server(status: 404, code: nil, message: "") : nil }
        #expect(second.sent == ["a", "b"])
        #expect(second.keys.first == first.keys.first)
        #expect(second.keys.last != first.keys.first)
        #expect(attempt.filed == "b")
    }

    @Test("while nothing says whether it was filed, the first body waits", arguments: [
        HLError.offline, .unauthorized, .rateLimited(retryAfter: nil), .idempotencyReplayInFlight,
        .server(status: 503, code: nil, message: ""), .decoding("")
    ])
    func undecided(error: HLError) async {
        let attempt = CreateAttempt<String>()
        _ = await send("a", attempt) { _ in .network(.timeout) }
        let second = await send("b", attempt) { _ in error }
        #expect(second.sent == ["a"])
        #expect(!second.landed)
        #expect(attempt.unanswered == "a")
        let third = await send("c", attempt)
        #expect(third.sent == ["a"])
        #expect(attempt.filed == "a")
    }
}
