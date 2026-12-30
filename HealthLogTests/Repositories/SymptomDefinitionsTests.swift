import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The person's own symptoms (#285): what adding, renaming, hiding,
/// ordering and deleting one sends, what a refusal says, and that the entry
/// page offers a symptom added from it.
@Suite("Symptom definitions (#285)", .serialized, .mockURLSession)
@MainActor
struct SymptomDefinitionsTests {
    /// What the store sent, in order.
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [String] = []

        func add(_ line: String) {
            lock.withLock { stored.append(line) }
        }

        var writes: [String] {
            lock.withLock { stored.filter { !$0.hasPrefix("GET") } }
        }
    }

    private nonisolated static let listJSON = """
    {"definitions":[\
    {"id":"a","label":"Aura","icon":"Zap","sortOrder":0,"isActive":true,"code":null},\
    {"id":"b","label":"Fieber","icon":null,"sortOrder":3,"isActive":true,"code":"FEVER"},\
    {"id":"c","label":"Schwindel","icon":null,"sortOrder":5,"isActive":false,"code":null}],"limit":30}
    """

    private nonisolated static func answer(_ req: URLRequest, status: Int = 200, _ body: String) -> (HTTPURLResponse, Data) {
        (
            HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
            Data(body.utf8)
        )
    }

    private func makeStore() -> SymptomDefinitionsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.2",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return SymptomDefinitionsStore(repository: SymptomEventsRepository(api: api))
    }

    /// Answers the list and every write, and logs what was asked.
    private func installServer(_ log: Log) {
        MockURLProtocol.install { req in
            let method = req.httpMethod ?? "GET"
            let query = req.url!.query.map { "?\($0)" } ?? ""
            log.add("\(method) \(req.url!.path)\(query)")
            if method == "GET" { return Self.answer(req, #"{"data":\#(Self.listJSON),"error":null}"#) }
            return Self.answer(req, #"{"data":{"id":"new","label":"Neu","deleted":true},"error":null}"#)
        }
    }

    private func object(_ body: some Encodable) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
    }

    // MARK: - Model

    @Test("Icon and Apple Health code decode; an older list without them still does")
    func decodes() throws {
        let list = try JSONDecoder().decode(SymptomDefinitionList.self, from: Data(Self.listJSON.utf8)).definitions
        #expect(list.map(\.icon) == ["Zap", nil, nil])
        #expect(list.map(\.isBuiltIn) == [false, true, false])
        let old = try JSONDecoder().decode(SymptomDefinition.self, from: Data(#"{"id":"x","label":"Alt"}"#.utf8))
        #expect(old.icon == nil)
        #expect(!old.isBuiltIn)
    }

    @Test("An edit sends only what changed; the shown fallback icon is no edit")
    func patch() throws {
        let stored = SymptomDefinition(id: "a", label: "Aura", icon: nil)
        #expect(SymptomDefinitionPatch.between(stored, label: "Aura", icon: SymptomIcon.fallback).isEmpty)
        let renamed = try object(SymptomDefinitionPatch.between(stored, label: "Lichtblitze", icon: "Zap"))
        #expect(Set(renamed.keys) == ["label", "icon"])
        #expect(try object(SymptomDefinitionPatch(isActive: false)).keys.first == "isActive")
    }

    @Test("Every icon of the server's list has a name of its own and a symbol")
    func icons() {
        #expect(SymptomIcon.allowList.count == 20)
        for icon in SymptomIcon.allowList {
            #expect(SymptomIconName.own[icon] != nil || MoodTagIconName.names[icon] != nil, "\(icon) has no name")
            #expect(icon == "Tag" || SymptomIcon.systemImage(icon) != "tag", "\(icon) has no symbol")
        }
    }

    // MARK: - Order

    @Test("A move swaps the places of two neighbours and writes nothing else")
    func moveSwaps() {
        let list = [
            SymptomDefinition(id: "a", label: "A", sortOrder: 0),
            SymptomDefinition(id: "b", label: "B", sortOrder: 3),
            SymptomDefinition(id: "c", label: "C", sortOrder: 7)
        ]
        #expect(SymptomOrder.changes(list, moving: "b", by: 1) == [.init(id: "b", sortOrder: 7), .init(id: "c", sortOrder: 3)])
        #expect(SymptomOrder.changes(list, moving: "a", by: -1).isEmpty)
        #expect(SymptomOrder.changes(list, moving: "c", by: 1).isEmpty)
        #expect(SymptomOrder.changes(list, moving: "x", by: 1).isEmpty)
    }

    @Test("Symptoms on the same place are numbered anew")
    func moveRenumbers() {
        let list = ["a", "b", "c"].map { SymptomDefinition(id: $0, label: $0, sortOrder: 0) }
        #expect(SymptomOrder.changes(list, moving: "c", by: -1) == [.init(id: "c", sortOrder: 1), .init(id: "b", sortOrder: 2)])
    }

    // MARK: - Store

    @Test("Shown and hidden symptoms stand apart, in the server's order")
    func load() async {
        installServer(Log())
        let store = makeStore()
        await store.load()
        #expect(store.state == .loaded)
        #expect(store.shown.map(\.id) == ["a", "b"])
        #expect(store.hidden.map(\.id) == ["c"])
    }

    @Test("Every change goes to its route; deleting takes the entries with it")
    func writes() async {
        let log = Log()
        installServer(log)
        let store = makeStore()
        await store.load()
        let refusal = await store.create(label: "Neu", icon: "Tag")
        #expect(refusal == nil)
        await store.setShown(store.shown[0], false)
        await store.move(store.shown[0], by: 1)
        await store.delete(store.hidden[0])
        let base = "/api/symptoms/definitions"
        #expect(log.writes == [
            "POST \(base)", "PATCH \(base)/a", "PATCH \(base)/a", "PATCH \(base)/b", "DELETE \(base)/c?purge=true"
        ])
        #expect(store.mutationError == nil)
    }

    @Test("At the limit the refusal says to hide one, and the list stays")
    func limit() async {
        MockURLProtocol.install { req in
            if req.httpMethod == "GET" { return Self.answer(req, #"{"data":\#(Self.listJSON),"error":null}"#) }
            return Self.answer(
                req,
                status: 422,
                #"{"data":null,"error":"Symptom limit reached (30)","meta":{"errorCode":"symptoms.definition.limitReached","limit":30}}"#
            )
        }
        let store = makeStore()
        await store.load()
        let refusal = await store.create(label: "Neu", icon: "Tag")
        #expect(refusal == String(localized: "symptoms.manage.limitReached"))
        #expect(store.shown.count == 2)
    }

    // MARK: - Entry page

    @Test("A symptom added on the entry page joins the chips once")
    func offered() {
        let known = [SymptomDefinition(id: "a", label: "Aura")]
        let new = SymptomDefinition(id: "n", label: "Neu")
        #expect(SymptomEventSheet.offered(known, added: [new]).map(\.id) == ["a", "n"])
        #expect(SymptomEventSheet.offered(known + [new], added: [new]).map(\.id) == ["a", "n"])
    }

    @Test("Defining a symptom takes the right to manage the record, reading it does not")
    func route() {
        let path = SymptomEventsRepository.definitionsPath
        #expect(APIClient.recordRoute(for: path) == .section(.illness))
        #expect(APIClient.recordRoute(for: path, method: .post) == .manage(.illness))
        #expect(APIClient.recordRoute(for: path + "/a", method: .patch) == .manage(.illness))
        #expect(APIClient.recordRoute(for: SymptomEventsRepository.eventsPath, method: .post) == .section(.illness))
    }
}
