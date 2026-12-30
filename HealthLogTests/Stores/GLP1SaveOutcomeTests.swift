import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The GLP-1 journal stores answer every save, so their sheets can stay open
/// on a failure instead of closing over a lost entry. A row the server refused
/// is taken back off the device, so a second attempt does not log it twice.
/// Real `APIClient` over a stubbed `URLSession`.
@MainActor
@Suite("GLP-1 save outcomes", .serialized, .mockURLSession)
struct GLP1SaveOutcomeTests {
    private let medID = "med-1"

    private func makeLocalRepo() throws -> GLP1LocalRepository {
        let container = try GLP1LocalStore.makeInMemory()
        return GLP1LocalRepository(store: GLP1LocalStore(modelContainer: container))
    }

    private func makeServerRepo(outbox: OutboxQueue? = nil) throws -> MedicationTherapyLogRepository {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            cfAccessClientID: nil,
            cfAccessClientToken: nil,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try MedicationTherapyLogRepository(api: api, outbox: outbox ?? OutboxQueue(inMemory: true))
    }

    private static func respond(_ status: Int, _ body: String) {
        MockURLProtocol.install { req in
            (
                HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                Data(body.utf8)
            )
        }
    }

    private static let validationError = #"{"data":null,"error":{"code":"VALIDATION","message":"Invalid entry"}}"#

    private static let sideEffectRow = #"""
    {"data":{"id":"se-1","userId":"u-1","medicationId":"med-1","category":"GI","entry":"NAUSEA",
    "severity":3,"occurredAt":"2026-05-01T08:00:00Z","notes":null,
    "createdAt":"2026-05-01T08:00:01Z","updatedAt":"2026-05-01T08:00:01Z"}}
    """#

    /// What one save left behind: the store, its answer and the rows on the device.
    private struct Outcome<Store> {
        let store: Store
        let failure: HLError?
        let stored: Int
    }

    private static let notFound = #"{"data":null,"error":"Not found"}"#
    private static let brokenCreated = #"{"data":{"unexpected":true}}"#
    private static let unavailable = #"{"data":null,"error":"Service unavailable"}"#

    private func logSideEffect(status: Int, body: String) async throws -> Outcome<SideEffectsLogbookStore> {
        let local = try makeLocalRepo()
        let store = try SideEffectsLogbookStore(medicationID: medID, repo: local, serverRepo: makeServerRepo())
        Self.respond(status, body)
        let failure = await store.log(loggedAt: .now, kind: .nausea, severity: 2, note: "after lunch")
        let stored = try await local.sideEffects(medicationID: medID, sinceDays: 90).count
        return Outcome(store: store, failure: failure, stored: stored)
    }

    // MARK: - Entries of another device, and entries logged offline

    /// The side-effect routes of one medication: a list that holds what was
    /// posted, `503` for a POST while `isOffline`, and every DELETE noted.
    private final class Logbook: @unchecked Sendable {
        private let lock = NSLock()
        private var _rows: [[String: Any]] = []
        private var _deleted: [String] = []
        private var _isOffline = false

        var deleted: [String] {
            lock.withLock { _deleted }
        }

        var count: Int {
            lock.withLock { _rows.count }
        }

        func setOffline(_ value: Bool) {
            lock.withLock { _isOffline = value }
        }

        func add(id: String, entry: String, severity: Int, occurredAt: String) {
            lock.withLock {
                _rows.append([
                    "id": id, "userId": "u-1", "medicationId": "med-1", "category": "GI", "entry": entry,
                    "severity": severity, "occurredAt": occurredAt, "notes": NSNull(),
                    "createdAt": occurredAt, "updatedAt": occurredAt
                ])
            }
        }

        /// Deleted by another device.
        func takeAway(_ id: String) {
            lock.withLock { _rows.removeAll { $0["id"] as? String == id } }
        }

        func install() {
            MockURLProtocol.install { [self] req in
                let path = req.url!.path
                func reply(_ status: Int, _ data: Any) throws -> (HTTPURLResponse, Data?) {
                    let body = try JSONSerialization.data(withJSONObject: ["data": data])
                    return (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
                }
                guard path.contains("/side-effects") else { return try reply(404, NSNull()) }
                switch req.httpMethod {
                case "POST":
                    if lock.withLock({ _isOffline }) { return try reply(503, NSNull()) }
                    let sent = try JSONSerialization.jsonObject(with: Self.body(of: req)) as? [String: Any] ?? [:]
                    let id = "se-\(count + 1)"
                    add(
                        id: id,
                        entry: sent["entry"] as? String ?? "",
                        severity: sent["severity"] as? Int ?? 0,
                        occurredAt: sent["occurredAt"] as? String ?? ""
                    )
                    return try reply(201, lock.withLock { _rows.last ?? [:] })
                case "DELETE":
                    let id = path.split(separator: "/").last.map(String.init) ?? ""
                    let existed = lock.withLock {
                        let before = _rows.count
                        _deleted.append(id)
                        _rows.removeAll { $0["id"] as? String == id }
                        return _rows.count < before
                    }
                    return try reply(existed ? 200 : 404, ["id": id, "deleted": existed])
                default:
                    let rows = lock.withLock { _rows }
                    return try reply(200, ["items": rows, "meta": ["total": rows.count]])
                }
            }
        }

        private static func body(of request: URLRequest) -> Data {
            if let body = request.httpBody { return body }
            guard let stream = request.httpBodyStream else { return Data() }
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(buffer, count: read)
            }
            return data
        }
    }

    @Test("an entry from the web or another device is deleted on the server too")
    func deleteReachesServerOnlyEntry() async throws {
        let book = Logbook()
        book.install()
        let recent = ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600))
        book.add(id: "se-web", entry: "NAUSEA", severity: 3, occurredAt: recent)
        let store = try SideEffectsLogbookStore(medicationID: medID, repo: makeLocalRepo(), serverRepo: makeServerRepo())
        await store.load()
        #expect(store.entries.map(\.id) == ["se-web"])

        #expect(await store.delete(id: "se-web"))
        #expect(book.deleted == ["se-web"])
        await store.load()
        #expect(store.entries.isEmpty, "it does not come back")
    }

    @Test("an entry that is already gone on the server counts as deleted")
    func deleteOfAGoneEntry() async throws {
        let book = Logbook()
        book.install()
        let recent = ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600))
        book.add(id: "se-web", entry: "NAUSEA", severity: 3, occurredAt: recent)
        let store = try SideEffectsLogbookStore(medicationID: medID, repo: makeLocalRepo(), serverRepo: makeServerRepo())
        await store.load()
        book.takeAway("se-web")

        #expect(await store.delete(id: "se-web"))
        #expect(store.entries.isEmpty)
        #expect(store.error == nil)
    }

    @Test("an entry logged offline stands there once after it was sent, and its delete reaches the server")
    func offlineEntryIsNotDoubled() async throws {
        let book = Logbook()
        book.install()
        book.setOffline(true)
        let local = try makeLocalRepo()
        let server = try makeServerRepo()
        let store = SideEffectsLogbookStore(medicationID: medID, repo: local, serverRepo: server)
        // Two at different times: each finds its own copy.
        let first = Date.now.addingTimeInterval(-7200)
        await store.log(loggedAt: first, kind: .nausea, severity: 2, note: nil)
        await store.log(loggedAt: first.addingTimeInterval(1800), kind: .nausea, severity: 2, note: nil)
        #expect(store.entries.count == 2)

        // The outbox sends them later.
        book.setOffline(false)
        for entry in store.entries {
            let body = MedicationSideEffectCreate(entry: "NAUSEA", severity: 2, occurredAt: entry.loggedAt, notes: nil)
            _ = try await server.replayCreateSideEffect(medicationID: medID, body: body, idempotencyKey: entry.id)
        }
        await store.load()
        #expect(store.entries.count == 2)
        #expect(Set(store.entries.compactMap(\.serverID)) == ["se-1", "se-2"])
        #expect(try await local.sideEffectServerID(localID: store.entries[0].id) == store.entries[0].serverID)

        let gone = store.entries[0]
        #expect(await store.delete(id: gone.id))
        #expect(book.deleted == [gone.serverID].compactMap(\.self))
        await store.load()
        #expect(store.entries.count == 1)
    }

    @Test("an entry deleted before it was sent never reaches the server")
    func deleteTakesTheWaitingEntryBack() async throws {
        let book = Logbook()
        book.install()
        book.setOffline(true)
        let outbox = try OutboxQueue(inMemory: true)
        let store = try SideEffectsLogbookStore(
            medicationID: medID,
            repo: makeLocalRepo(),
            serverRepo: makeServerRepo(outbox: outbox)
        )
        await store.log(loggedAt: .now, kind: .vomiting, severity: 4, note: nil)
        #expect(await outbox.snapshot.count == 1)
        let id = try #require(store.entries.first?.id)
        #expect(await store.delete(id: id))
        #expect(await outbox.snapshot.isEmpty, "nothing is left to send")
        await store.load()
        #expect(store.entries.isEmpty)
    }

    private func addPen(status: Int, body: String) async throws -> Outcome<PenInventoryStore> {
        let local = try makeLocalRepo()
        let store = try PenInventoryStore(medicationID: medID, repo: local, serverRepo: makeServerRepo())
        Self.respond(status, body)
        let failure = await store.add(
            manufacturer: "Novo Nordisk", doseStrength: "1 mg", dispensedAt: .now, firstUsedAt: nil, notes: nil
        )
        let stored = try await local.pens(medicationID: medID).count
        return Outcome(store: store, failure: failure, stored: stored)
    }

    // MARK: - Side effects

    @Test("A side effect the server rejects as invalid is taken back and reported")
    func sideEffectRejected() async throws {
        let outcome = try await logSideEffect(status: 422, body: Self.validationError)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure != nil)
        #expect(store.entries.isEmpty)
        #expect(stored == 0, "a rejected entry must not stay on the device")
        #expect(store.error == nil, "the sheet shows the failure, not the banner")
    }

    @Test("A side effect the server accepts reports success and shows the row")
    func sideEffectSaved() async throws {
        let outcome = try await logSideEffect(status: 201, body: Self.sideEffectRow)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.entries.count == 1)
        #expect(stored == 1)
        #expect(store.error == nil)
    }

    @Test("A side effect whose 2xx answer will not decode stays, with a banner")
    func sideEffectUndecodableAnswerStays() async throws {
        let outcome = try await logSideEffect(status: 201, body: Self.brokenCreated)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.entries.count == 1)
        #expect(stored == 1, "the server has the entry, so the device keeps it")
        #expect(store.error != nil)
    }

    @Test("A side effect on a server without the route stays on the device")
    func sideEffectUnknownRouteStays() async throws {
        let outcome = try await logSideEffect(status: 404, body: Self.notFound)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.entries.count == 1)
        #expect(stored == 1)
        #expect(store.error != nil)
    }

    @Test("A side effect while the server is unavailable is queued and stays")
    func sideEffectQueuedStays() async throws {
        let outcome = try await logSideEffect(status: 503, body: Self.unavailable)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.entries.count == 1)
        #expect(stored == 1)
        #expect(store.error == nil, "a queued write is not an error")
    }

    // MARK: - Pens

    @Test("A pen the server rejects as invalid is taken back and reported")
    func penRejected() async throws {
        let outcome = try await addPen(status: 422, body: Self.validationError)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure != nil)
        #expect(store.pens.isEmpty)
        #expect(stored == 0)
        #expect(store.error == nil)
    }

    @Test("A pen whose 2xx answer will not decode stays, with a banner")
    func penUndecodableAnswerStays() async throws {
        let outcome = try await addPen(status: 201, body: Self.brokenCreated)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.pens.count == 1)
        #expect(stored == 1)
        #expect(store.error != nil)
    }

    @Test("A pen on a server without the route stays on the device")
    func penUnknownRouteStays() async throws {
        let outcome = try await addPen(status: 404, body: Self.notFound)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.pens.count == 1)
        #expect(stored == 1)
        #expect(store.error != nil)
    }

    @Test("A pen while the server is unavailable is queued and stays")
    func penQueuedStays() async throws {
        let outcome = try await addPen(status: 503, body: Self.unavailable)
        let (store, failure, stored) = (outcome.store, outcome.failure, outcome.stored)
        #expect(failure == nil)
        #expect(store.pens.count == 1)
        #expect(stored == 1)
        #expect(store.error == nil)
    }

    @Test("Saving a titration step answers success, deleting reports it too")
    func titrationAnswers() async throws {
        let store = try TitrationLadderStore(medicationID: medID, catalogDrug: nil, repo: makeLocalRepo())

        let failure = await store.add(effectiveFrom: .now, doseMg: 0.5, note: nil)
        #expect(failure == nil)
        let id = try #require(store.localSteps.first?.id)

        let deleted = await store.delete(id: id)
        #expect(deleted)
        #expect(store.localSteps.isEmpty)
        #expect(store.error == nil)
    }

    /// #169 — a site belongs to a dose; without one (and without a server)
    /// there is nothing to write and nothing fails.
    @Test("Setting a site without a recorded dose answers no write")
    func injectionSiteAnswers() async throws {
        let store = try InjectionSiteStore(medicationID: medID, repo: makeLocalRepo())
        await store.load(serverIntakes: [])
        let written = await store.setSiteOnLastInjection(.thighLeft)
        #expect(!written)
        #expect(!store.canSetSite)
        #expect(store.error == nil)
        #expect(store.notice == nil)
    }
}
