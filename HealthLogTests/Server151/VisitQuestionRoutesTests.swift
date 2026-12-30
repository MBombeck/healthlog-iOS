import Foundation
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// Questions for a visit against the server's contract (#311): one route
/// per edit, the answer's list adopted, and a refusal that loses no text.
@Suite("Visit questions, contract 1.51")
struct VisitQuestionContractTests {
    private static let visit = "cmy37ft6m00e017zkmem6qh0f"
    private static let plane = "cmy37ftaj00e717zkkixgcdeu"

    @Test("a visit and the list bring the questions with their ids; a visit without the field was not read with them")
    func read() throws {
        let visit: Visit = try Contract151.answer("visitq/encounters-id.get")
        #expect(visit.questions == [
            VisitQuestion(id: "cmy37ft7f00e317zkxrj0vw6e", text: "Can I take the tablet in the evening?"),
            VisitQuestion(id: "cmy37ft8600e517zk3b2wtlcw", text: "Is a new blood test needed?")
        ])
        let list: VisitList = try Contract151.answer("visitq/encounters.get")
        #expect(list.upcoming.first?.questions == visit.questions)
        let row = try JSONDecoder.hlDefault.decode(Visit.self, from: Data(#"{"id":"a","occurredAt":"2027-01-14T09:30:00.000Z"}"#.utf8))
        #expect(row.questions == nil)
        #expect(try JSONDecoder.hlDefault.decode(Visit.self, from: JSONEncoder.hlDefault.encode(visit)).questions == visit.questions)
    }

    @Test("adding, ticking and deleting each go to their own route with the server's own bodies")
    func requests() throws {
        // The app's own name of a question is the key of its first send.
        let key = IdempotencyKey(raw: "0b9f6a1e-app-question")
        let add = try VisitsRepository.questionRequest(id: Self.visit, .add(text: "Can I travel by plane?"), idempotencyKey: key)
        #expect(add.method == .post)
        #expect(add.path == "/api/encounters/\(Self.visit)/questions")
        #expect(add.idempotencyKey == key)
        #expect(try Contract151.matches(add.body, "visitq/encounters-id-questions.post-external-id"))
        let tick = try VisitsRepository.questionRequest(id: Self.visit, .tick(id: Self.plane, done: true))
        #expect(tick.method == .patch)
        #expect(tick.path == "/api/encounters/\(Self.visit)/questions/\(Self.plane)")
        #expect(try Contract151.matches(tick.body, "visitq/encounters-id-questions-questionid.patch"))
        let remove = try VisitsRepository.questionRequest(id: Self.visit, .remove(id: Self.plane))
        #expect(remove.method == .delete)
        #expect(remove.path == tick.path)
        #expect(remove.body == nil)
    }

    @Test("the visit's own form never names the questions, so it cannot drop a line of another device")
    func patchLeavesQuestions() throws {
        var draft = VisitDraft(at: .now)
        draft.reason = "Annual check"
        let sent = try JSONEncoder.hlDefault.encode(draft.createBody())
        #expect(!Contract151.sent(sent).contains("questions"))
        let fields = Set(Mirror(reflecting: VisitPatch()).children.compactMap(\.label))
        #expect(fields.isDisjoint(with: ["questions", "questionsRevision"]))
    }

    @Test("every answer is the whole list as it stands", arguments: [
        ("post", 3), ("post-external-id", 4), ("post-external-id-repeat", 4), ("questionid.patch", 3), ("questionid.delete", 2), (
            "questionid.delete-repeat",
            2
        )
    ])
    func answers(name: String, count: Int) throws {
        let route = name.hasPrefix("post") ? "visitq/encounters-id-questions.\(name)" : "visitq/encounters-id-questions-\(name)"
        let answer: VisitQuestionsAnswer = try Contract151.answer(route)
        #expect(answer.questions.count == count)
        #expect(answer.questions.allSatisfy { $0.id != nil })
    }

    @Test("the refusals are told apart by their code")
    func refusals() throws {
        func refusal(_ name: String, _ status: Int) throws -> VisitQuestionRefusal? {
            try VisitQuestionRefusal(Contract151.refusal("visitq/encounters-id-questions\(name)", status: status))
        }
        #expect(try refusal(".post-locked", 409) == .locked)
        #expect(try refusal("-questionid.patch-locked", 409) == .locked)
        #expect(try refusal("-questionid.delete-locked", 409) == .locked)
        #expect(try refusal("-questionid.patch-question-not-found", 404) == .gone)
        #expect(try refusal(".post-limit", 422) == .full)
        #expect(try refusal(".post-invalid", 422) == nil)
        #expect(try VisitsRepository.isVisitNotFound(Contract151.refusal(
            "visitq/encounters-id-questions.post-visit-not-found",
            status: 404
        )))
        #expect(VisitQuestionRefusal(HLError.server(status: 409, code: nil, message: "")) == nil)
    }

    @Test("what an edit does to the list")
    func applied() {
        let list = [VisitQuestion(id: "a", text: "A"), VisitQuestion(id: "b", text: "B")]
        #expect(VisitQuestionEdit.add(text: "C").applied(to: list).map(\.text) == ["A", "B", "C"])
        #expect(VisitQuestionEdit.add(text: "C", done: true, index: 1).applied(to: list).map(\.text) == ["A", "C", "B"])
        #expect(VisitQuestionEdit.add(text: "C", index: 40).applied(to: list).map(\.text) == ["A", "B", "C"])
        #expect(VisitQuestionEdit.tick(id: "b", done: true).applied(to: list).map(\.done) == [false, true])
        #expect(VisitQuestionEdit.remove(id: "a").applied(to: list).map(\.text) == ["B"])
        #expect(VisitQuestionEdit.remove(id: "gone").applied(to: list) == list)
    }

    @Test("a text is cut at 500 UTF-16 units, never inside a character; a blank one is none")
    func trimming() {
        #expect(VisitQuestionsContract.trimmed("  Frage? \n") == "Frage?")
        #expect(VisitQuestionsContract.trimmed(" \n ") == nil)
        #expect(VisitQuestionsContract.trimmed(String(repeating: "x", count: 500))?.utf16.count == 500)
        #expect(VisitQuestionsContract.trimmed(String(repeating: "x", count: 5000))?.utf16.count == 500)
        let family = "👨‍👩‍👧‍👦"
        let cut = VisitQuestionsContract.trimmed(String(repeating: family, count: 300)) ?? ""
        #expect(cut.utf16.count <= 500)
        #expect(cut.allSatisfy { String($0) == family })
    }
}

/// The store around those routes, against the mocked server.
@Suite("Visit questions in the store", .serialized, .mockURLSession)
@MainActor
struct VisitQuestionStoreTests {
    private static let list = [VisitQuestion(id: "a", text: "A"), VisitQuestion(id: "b", text: "B")]

    private static func makeOutbox() -> OutboxQueue {
        guard let outbox = try? OutboxQueue(inMemory: true, currentOwnerProvider: { "me" }) else { preconditionFailure("outbox") }
        return outbox
    }

    private static func makeStore(undo: UndoCoordinator? = nil, outbox: OutboxQueue = makeOutbox()) -> VisitsStore {
        makeWorld(undo: undo, outbox: outbox).store
    }

    /// The store and the replay that sends what it left in `outbox`.
    private static func makeWorld(
        undo: UndoCoordinator? = nil,
        outbox: OutboxQueue,
        isOpen: @escaping @Sendable () -> Bool = { true }
    ) -> (store: VisitsStore, replay: OutboxReplayService) {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let visits = VisitsRepository(api: api, outbox: outbox)
        let store = VisitsStore(repository: visits, undo: undo, writesAllowed: { true })
        store.seedForTesting(VisitList(upcoming: [
            Visit(id: "v", occurredAt: .now.addingTimeInterval(86400), status: "PLANNED", questions: list)
        ]))
        let replay = OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            visitsRepo: visits,
            isFeatureOpen: { $0 != .encounterQuestions || isOpen() },
            currentUserProvider: { "me" },
            attemptBackoff: 0
        )
        return (store, replay)
    }

    /// Keeps method, path, key and body of every request and answers each one
    /// from `answer`.
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [URLRequest] = []

        var lines: [String] {
            lock.withLock { requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } }
        }

        var keys: [String?] {
            lock.withLock { requests.map { $0.value(forHTTPHeaderField: "Idempotency-Key") } }
        }

        init(_ answer: @escaping @Sendable (URLRequest) -> (Int, String)) {
            MockURLProtocol.install { [self] request in
                lock.withLock { requests.append(request) }
                let (status, body) = answer(request)
                let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }
        }
    }

    private nonisolated static func answer(_ questions: String) -> String {
        #"{"data":{"questions":[\#(questions)],"questionsRevision":"r"},"error":null}"#
    }

    private nonisolated static func refusal(_ code: String) -> String {
        #"{"data":null,"error":"no","meta":{"errorCode":"\#(code)"}}"#
    }

    @Test("two quick ticks go out one after the other and both stand")
    func inTurn() async {
        let store = Self.makeStore()
        // As the server does: every answer is the list with all ticks so far.
        // Which of the two goes out first is not fixed.
        let ticked = Mutex<Set<String>>([])
        let sent = Sent { request in
            let done = ticked.withLock { all in
                all.insert(request.url?.lastPathComponent ?? "")
                return all
            }
            return (200, Self.answer(["a", "b"].map {
                #"{"id":"\#($0)","text":"\#($0.uppercased())","done":\#(done.contains($0))}"#
            }.joined(separator: ",")))
        }
        async let one = store.editQuestions(.tick(id: "a", done: true), for: "v")
        async let two = store.editQuestions(.tick(id: "b", done: true), for: "v")
        #expect(await one)
        #expect(await two)
        #expect(sent.lines.sorted() == ["PATCH /api/encounters/v/questions/a", "PATCH /api/encounters/v/questions/b"])
        #expect(store.visit(id: "v")?.questions?.map(\.done) == [true, true])
    }

    @Test("the answer brings the lines another device added")
    func adopts() async {
        let store = Self.makeStore()
        _ = Sent { _ in
            (201, Self.answer(#"{"id":"a","text":"A","done":false},{"id":"z","text":"Z","done":false},{"id":"c","text":"C","done":false}"#))
        }
        #expect(await store.editQuestions(.add(text: "C"), for: "v"))
        #expect(store.visit(id: "v")?.questions?.map(\.id) == ["a", "z", "c"])
    }

    /// What the server answers about a visit that was closed meanwhile.
    private nonisolated static let closed =
        #"{"data":{"id":"v","occurredAt":"2027-01-14T09:30:00.000Z","status":"DONE","questions":[{"id":"a","text":"A","done":false}]},"error":null}"#

    private static func texts(_ questions: [UnsentVisitQuestion]) -> [String] {
        questions.map { if case let .add(text, _, _) = $0.edit { text } else { "" } }
    }

    @Test("a closed visit refuses the question: the sentence says why, and its words stay, also after a restart")
    func locked() async throws {
        let outbox = Self.makeOutbox()
        let store = Self.makeStore(outbox: outbox)
        let sent = Sent { request in
            request.httpMethod == "POST" ? (409, Self.refusal("encounter.questions-locked")) : (200, Self.closed)
        }
        #expect(await store.editQuestions(.add(text: "C"), for: "v"), "kept, so the field may go empty")
        #expect(sent.lines == ["POST /api/encounters/v/questions", "GET /api/encounters/v"])
        #expect(store.visit(id: "v")?.status == "DONE")
        #expect(store.visit(id: "v")?.questions?.map(\.text) == ["A"])
        #expect(store.lastError == String(localized: "visits.questions.locked"))
        #expect(Self.texts(store.refusedQuestions(for: "v")) == ["C"])
        #expect(await outbox.snapshot.isEmpty, "never sent again by itself")

        let next = Self.makeStore(outbox: outbox)
        await next.refresh(id: "v")
        let kept = try #require(next.refusedQuestions(for: "v").first)
        // A judged request is answered the same under its key for a day.
        await next.sendAgain(kept, for: "v")
        #expect(Self.texts(next.refusedQuestions(for: "v")) == ["C"], "one, not two")
        let posts = zip(sent.lines, sent.keys).filter { $0.0.hasPrefix("POST") }.map(\.1)
        #expect(Set(posts).count == 2)
        let again = try #require(next.refusedQuestions(for: "v").first)
        await next.discard(again, for: "v")
        #expect(next.refusedQuestions(for: "v").isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    @Test("without a connection questions and ticks stay on the page and go out in order under their first key")
    func offline() async {
        let outbox = Self.makeOutbox()
        let world = Self.makeWorld(outbox: outbox)
        let down = Sent { _ in (503, #"{"data":null,"error":"no"}"#) }
        #expect(await world.store.editQuestions(.add(text: "C"), for: "v"))
        #expect(await world.store.editQuestions(.tick(id: "a", done: true), for: "v"))
        #expect(await world.store.editQuestions(.add(text: "D"), for: "v"))
        #expect(world.store.lastError == nil)
        #expect(world.store.visit(id: "v")?.questions?.map(\.text) == ["A", "B", "C", "D"])
        #expect(world.store.visit(id: "v")?.questions?.map(\.done) == [true, false, false, false])
        #expect(world.store.refusedQuestions(for: "v").isEmpty)

        let up = Sent { _ in (200, Self.answer(#"{"id":"a","text":"A","done":true}"#)) }
        await world.replay.runOnce()
        #expect(up.lines == [
            "POST /api/encounters/v/questions", "PATCH /api/encounters/v/questions/a", "POST /api/encounters/v/questions"
        ])
        #expect(Set(up.keys).isSubset(of: Set(down.keys)))
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("a waiting question the closed visit refuses later is shown again, and its tick is let go")
    func refusedLater() async {
        let outbox = Self.makeOutbox()
        let world = Self.makeWorld(outbox: outbox)
        _ = Sent { _ in (503, #"{"data":null,"error":"no"}"#) }
        #expect(await world.store.editQuestions(.add(text: "C"), for: "v"))
        #expect(await world.store.editQuestions(.tick(id: "a", done: true), for: "v"))
        _ = Sent { request in
            request.httpMethod == "GET" ? (200, Self.closed) : (409, Self.refusal("encounter.questions-locked"))
        }
        await world.replay.runOnce()
        await world.store.refresh(id: "v")
        #expect(world.store.visit(id: "v")?.questions == [VisitQuestion(id: "a", text: "A")])
        #expect(Self.texts(world.store.refusedQuestions(for: "v")) == ["C"])
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 1)
    }

    @Test("a server without the feature is sent nothing that waits, and nothing is lost until it is back")
    func featureGone() async {
        let outbox = Self.makeOutbox()
        let isOpen = Mutex(false)
        let world = Self.makeWorld(outbox: outbox, isOpen: { isOpen.withLock { $0 } })
        _ = Sent { _ in (503, #"{"data":null,"error":"no"}"#) }
        #expect(await world.store.editQuestions(.add(text: "C"), for: "v"))
        let older = Sent { _ in (404, #"{"data":null,"error":"no"}"#) }
        await world.replay.runOnce()
        #expect(older.lines.isEmpty)
        #expect(await outbox.snapshot.count == 1)
        isOpen.withLock { $0 = true }
        let back = Sent { _ in (201, Self.answer(#"{"id":"c","text":"C","done":false}"#)) }
        await world.replay.runOnce()
        #expect(back.lines == ["POST /api/encounters/v/questions"])
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("a question that did arrive although its answer was lost is not shown twice")
    func arrivedAnyway() async {
        let store = Self.makeStore()
        MockURLProtocol.install { _ in throw URLError(.networkConnectionLost) }
        #expect(await store.editQuestions(.add(text: "C"), for: "v"))
        #expect(store.visit(id: "v")?.questions?.map(\.text) == ["A", "B", "C"])
        _ = Sent { _ in
            (
                200,
                #"{"data":{"id":"v","occurredAt":"2030-01-14T09:30:00.000Z","status":"PLANNED","questions":[{"id":"c","text":"C","done":false}]},"error":null}"#
            )
        }
        await store.refresh(id: "v")
        #expect(store.visit(id: "v")?.questions?.map(\.id) == ["c"])
    }

    @Test("the open page follows the outbox and reads what landed from the server")
    func follows() async throws {
        let outbox = Self.makeOutbox()
        let world = Self.makeWorld(outbox: outbox)
        _ = Sent { _ in (503, #"{"data":null,"error":"no"}"#) }
        #expect(await world.store.editQuestions(.add(text: "C"), for: "v"))
        let page = Task { await world.store.followQuestions(for: "v") }
        defer { page.cancel() }
        let list = #"{"id":"c","text":"C","done":false}"#
        _ = Sent { request in
            request.httpMethod == "GET"
                ? (
                    200,
                    #"{"data":{"id":"v","occurredAt":"2030-01-14T09:30:00.000Z","status":"PLANNED","questions":[\#(list)]},"error":null}"#
                )
                : (201, Self.answer(list))
        }
        await world.replay.runOnce()
        for _ in 0 ..< 300 where world.store.visit(id: "v")?.questions?.first?.id != "c" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(world.store.visit(id: "v")?.questions?.map(\.id) == ["c"])
    }

    @Test("the field holds no more than the server takes and keeps its words outside the view")
    func draft() {
        let store = Self.makeStore()
        store.setQuestionDraft(String(repeating: "x", count: 600), for: "v")
        #expect(store.questionDraft(for: "v").utf16.count == 500)
        #expect(store.questionDraft(for: "other").isEmpty)
        store.clearOnLogout()
        #expect(store.questionDraft(for: "v").isEmpty)
    }

    @Test("a deleted question can be put back where it stood")
    func undo() async {
        let undo = UndoCoordinator()
        let store = Self.makeStore(undo: undo)
        _ = Sent { _ in (200, Self.answer(#"{"id":"b","text":"B","done":false}"#)) }
        #expect(await store.editQuestions(.remove(id: "a"), for: "v"))
        #expect(store.visit(id: "v")?.questions?.map(\.id) == ["b"])
        #expect(undo.current?.message == String(localized: "visits.questions.deleted"))
        let back = Sent { _ in (201, Self.answer(#"{"id":"n","text":"A","done":false},{"id":"b","text":"B","done":false}"#)) }
        await undo.current?.undo()
        #expect(back.lines == ["POST /api/encounters/v/questions"])
        #expect(store.visit(id: "v")?.questions?.map(\.text) == ["A", "B"])
    }
}
