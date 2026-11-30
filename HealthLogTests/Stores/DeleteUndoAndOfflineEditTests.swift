import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping file_length

private let undoBaseURL = URL(string: "https://test.healthlog.local")!

/// A store with the undo coordinator and the outbox behind it.
private struct Rig<Store> {
    let store: Store
    let undo: UndoCoordinator
    let outbox: OutboxQueue
}

/// Records every request with its body; answers come from a per-test table.
private final class WireLog: @unchecked Sendable {
    struct Entry {
        let method: String
        let path: String
        let body: Data?

        var json: [String: Any]? {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func record(_ req: URLRequest) {
        let body = req.httpBody ?? req.httpBodyStream.flatMap(Self.consume)
        lock.withLock { entries.append(Entry(method: req.httpMethod ?? "", path: req.url?.path ?? "", body: body)) }
    }

    var writes: [Entry] {
        lock.withLock { entries.filter { $0.method != "GET" } }
    }

    private static func consume(_ stream: InputStream) -> Data? {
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

private func undoAPI() -> APIClient {
    let keychain = InMemoryKeychain()
    try? keychain.setString("token", forKey: KeychainKey.authToken)
    return APIClient(
        environment: AppEnvironment(baseURL: undoBaseURL, bundleID: "dev.healthlog.app", appVersion: "1.7.0", buildNumber: "1"),
        keychain: keychain,
        sessionConfiguration: .mock()
    )
}

/// Installs a handler: `answer(method, path)` gives status and body; every
/// request is logged first.
private func serve(_ log: WireLog, _ answer: @escaping @Sendable (String, String) -> (Int, String)) {
    MockURLProtocol.install { req in
        log.record(req)
        let (status, body) = answer(req.httpMethod ?? "", req.url?.path ?? "")
        let response = HTTPURLResponse(
            url: req.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        )!
        return (response, Data(body.utf8))
    }
}

/// `2026-11-22T08:15:00Z`, three days before the bug hunt: a reading that is
/// clearly not "now".
private let threeDaysAgo = Date(timeIntervalSince1970: 1_795_335_300)
private let threeDaysAgoWire = "2026-11-22T08:15:00"

// MARK: - H1

/// H1 (BUGHUNT-1-SYNC) — the undo of a delete must give the reading back as it
/// was: same id, same time. Before, every undo outside blood pressure on a new
/// server re-created the row through the capture path, stamped with the moment
/// of the tap.
@MainActor
@Suite("Delete undo keeps the reading's time (H1)", .serialized, .mockURLSession)
struct DeleteUndoKeepsTimeTests {
    private static let weight = HealthLog.Measurement(
        id: "m-1", kind: .weight, recordedAt: threeDaysAgo, value: .scalar(72.4), source: .manual
    )

    private func makeStore() throws -> Rig<MeasurementsStore> {
        let api = undoAPI()
        let outbox = try OutboxQueue(inMemory: true)
        let undo = UndoCoordinator()
        let store = MeasurementsStore(repo: MeasurementsRepository(api: api, outbox: outbox), undoCoordinator: undo)
        store.recent = [Self.weight]
        return Rig(store: store, undo: undo, outbox: outbox)
    }

    private nonisolated static let createdNow = #"{"data":{"id":"m-new","type":"WEIGHT","value":72.4,"measuredAt":"2030-01-01T00:00:00Z"}}"#

    @Test("a landed delete is undone by the restore route: same id, same time, no re-create")
    func landedDeleteIsRestored() async throws {
        let log = WireLog()
        serve(log) { method, path in
            switch (method, path) {
            case ("DELETE", _): (200, "{}")
            case ("POST", "/api/measurements/restore"): (200, #"{"data":{"restored":1}}"#)
            case ("POST", "/api/measurements"): (200, Self.createdNow)
            default: (200, #"{"data":{"measurements":[],"points":[]}}"#)
            }
        }
        let rig = try makeStore()
        let store = rig.store
        let undo = rig.undo

        #expect(await store.delete(Self.weight))
        await undo.performUndo()

        let restores = log.writes.filter { $0.path == "/api/measurements/restore" }
        #expect(restores.count == 1)
        #expect(restores.first?.json?["ids"] as? [String] == ["m-1"])
        #expect(!log.writes.contains { $0.method == "POST" && $0.path == "/api/measurements" }, "no second reading")
        let back = try #require(store.recent.first { $0.id == "m-1" })
        #expect(back.recordedAt == threeDaysAgo)
    }

    @Test("when the server has nothing to restore, the re-create carries the original time")
    func emptyRestoreRecreatesAtOriginalTime() async throws {
        let log = WireLog()
        serve(log) { method, path in
            switch (method, path) {
            case ("DELETE", _): (200, "{}")
            case ("POST", "/api/measurements/restore"): (200, #"{"data":{"restored":0}}"#)
            case ("POST", "/api/measurements"): (200, Self.createdNow)
            default: (200, #"{"data":{"measurements":[],"points":[]}}"#)
            }
        }
        let rig = try makeStore()
        let store = rig.store
        let undo = rig.undo

        _ = await store.delete(Self.weight)
        await undo.performUndo()

        let creates = log.writes.filter { $0.method == "POST" && $0.path == "/api/measurements" }
        #expect(creates.count == 1)
        let measuredAt = try #require(creates.first?.json?["measuredAt"] as? String)
        #expect(measuredAt.hasPrefix(threeDaysAgoWire), "the re-create keeps the reading's time, got \(measuredAt)")
    }

    @Test("a delete still waiting in the outbox is withdrawn: nothing goes out, the row keeps id and time")
    func queuedDeleteIsWithdrawn() async throws {
        let log = WireLog()
        serve(log) { method, path in
            switch (method, path) {
            case ("DELETE", _): (503, "{}")
            case ("POST", "/api/measurements"): (200, Self.createdNow)
            default: (200, #"{"data":{"restored":1,"measurements":[],"points":[]}}"#)
            }
        }
        let rig = try makeStore()
        let store = rig.store
        let undo = rig.undo
        let outbox = rig.outbox

        #expect(await !(store.delete(Self.weight)))
        #expect(await outbox.snapshot.map(\.kind) == [.deleteMeasurement])
        await undo.performUndo()

        #expect(await outbox.snapshot.isEmpty, "the DELETE never goes out")
        #expect(log.writes.allSatisfy { $0.method == "DELETE" }, "no restore, no re-create")
        #expect(store.recent.first { $0.id == "m-1" }?.recordedAt == threeDaysAgo)
    }

    // MARK: Mood

    private static let mood = MoodEntry(id: "mood-1", recordedAt: threeDaysAgo, score: 4, tags: [], note: "ok")

    private nonisolated static let moodCreatedNow = """
    {"data":{"id":"mood-new","mood":"GUT","tags":[],"moodLoggedAt":"2030-01-01T00:00:00Z","source":"MANUAL","note":"ok"}}
    """

    private func makeMoodStore() throws -> Rig<MoodStore> {
        let api = undoAPI()
        let outbox = try OutboxQueue(inMemory: true)
        let undo = UndoCoordinator()
        let store = MoodStore(repo: MoodRepository(api: api, outbox: outbox), undoCoordinator: undo)
        store.replaceEntriesForTesting([Self.mood])
        return Rig(store: store, undo: undo, outbox: outbox)
    }

    @Test("mood: a landed delete is undone by the restore route, the entry keeps id and time")
    func moodLandedDeleteIsRestored() async throws {
        let log = WireLog()
        serve(log) { method, path in
            switch (method, path) {
            case ("DELETE", _): (200, "{}")
            case ("POST", "/api/mood-entries/restore"): (200, #"{"data":{"restored":1}}"#)
            case ("POST", "/api/mood-entries"): (200, Self.moodCreatedNow)
            default: (200, #"{"data":[]}"#)
            }
        }
        let rig = try makeMoodStore()
        let store = rig.store
        let undo = rig.undo

        #expect(await store.delete(Self.mood))
        await undo.performUndo()

        let restores = log.writes.filter { $0.path == "/api/mood-entries/restore" }
        #expect(restores.count == 1)
        #expect(restores.first?.json?["ids"] as? [String] == ["mood-1"])
        #expect(!log.writes.contains { $0.method == "POST" && $0.path == "/api/mood-entries" }, "no second entry")
        #expect(store.entries.first { $0.id == "mood-1" }?.recordedAt == threeDaysAgo)
    }

    @Test("mood: a delete waiting in the outbox is withdrawn and nothing goes out")
    func moodQueuedDeleteIsWithdrawn() async throws {
        let log = WireLog()
        serve(log) { method, path in
            switch (method, path) {
            case ("DELETE", _): (503, "{}")
            case ("POST", "/api/mood-entries"): (200, Self.moodCreatedNow)
            default: (200, #"{"data":{"restored":1}}"#)
            }
        }
        let rig = try makeMoodStore()
        let store = rig.store
        let undo = rig.undo
        let outbox = rig.outbox

        _ = await store.delete(Self.mood)
        #expect(await outbox.snapshot.map(\.kind) == [.deleteMood])
        await undo.performUndo()

        #expect(await outbox.snapshot.isEmpty)
        #expect(log.writes.allSatisfy { $0.method == "DELETE" })
        #expect(store.entries.first { $0.id == "mood-1" }?.recordedAt == threeDaysAgo)
    }
}

// MARK: - M2

/// M2 (BUGHUNT-1-SYNC) — a reading captured offline stands under its `local-`
/// id. Deleting or correcting it before the sync must act on the waiting
/// create: nothing may arrive twice, and nothing the person corrected may
/// arrive in its first version.
@MainActor
@Suite("Offline capture, corrected or deleted before the sync (M2)", .serialized, .mockURLSession)
struct OfflineCapturedRowEditTests {
    private nonisolated static let created = #"{"data":{"id":"srv-1","type":"WEIGHT","value":72.0,"measuredAt":"2026-11-22T08:15:00Z"}}"#

    private func offlineStore() throws -> Rig<MeasurementsStore> {
        let log = WireLog()
        serve(log) { _, _ in (503, "{}") }
        let outbox = try OutboxQueue(inMemory: true)
        let undo = UndoCoordinator()
        let store = MeasurementsStore(repo: MeasurementsRepository(api: undoAPI(), outbox: outbox), undoCoordinator: undo)
        _ = log
        return Rig(store: store, undo: undo, outbox: outbox)
    }

    private func captureOffline(_ store: MeasurementsStore, value: Double) async throws -> HealthLog.Measurement {
        _ = await store.capture(kind: .weight, value: .scalar(value), note: nil, recordedAt: threeDaysAgo)
        let row = store.recent.first { $0.id.hasPrefix("local-") }
        return try #require(row)
    }

    @Test("delete before the sync withdraws the waiting create: the outbox is empty")
    func deleteWithdrawsTheCreate() async throws {
        let rig = try offlineStore()
        let store = rig.store
        let outbox = rig.outbox
        let row = try await captureOffline(store, value: 720)
        #expect(await outbox.snapshot.map(\.kind) == [.createMeasurement])

        _ = await store.delete(row)

        #expect(await outbox.snapshot.isEmpty, "neither the 720 kg nor a DELETE on a local id may go out")
        #expect(!store.recent.contains { $0.id == row.id })
    }

    @Test("a correction before the sync rewrites the waiting create: one create, the new value")
    func editRewritesTheCreate() async throws {
        let rig = try offlineStore()
        let store = rig.store
        let outbox = rig.outbox
        let row = try await captureOffline(store, value: 720)

        _ = await store.update(row, value: .scalar(72.0), recordedAt: threeDaysAgo, note: nil)

        let ops = await outbox.snapshot
        #expect(ops.map(\.kind) == [.createMeasurement], "no PUT on a local id")
        let queued = try JSONDecoder.hlDefault.decode(HealthLog.Measurement.self, from: #require(ops.first).payload)
        #expect(queued.value == .scalar(72.0))
        #expect(queued.recordedAt == threeDaysAgo)
    }

    @Test("offline capture, delete, undo: exactly one create waits, at the original time")
    func deleteThenUndoLeavesOneCreate() async throws {
        let rig = try offlineStore()
        let store = rig.store
        let undo = rig.undo
        let outbox = rig.outbox
        let row = try await captureOffline(store, value: 72)

        _ = await store.delete(row)
        await undo.performUndo()

        let ops = await outbox.snapshot
        #expect(ops.map(\.kind) == [.createMeasurement], "one reading, not two")
        let queued = try JSONDecoder.hlDefault.decode(HealthLog.Measurement.self, from: #require(ops.first).payload)
        #expect(queued.recordedAt == threeDaysAgo)
    }

    @Test("mood logged offline, then deleted: nothing waits")
    func moodDeleteWithdrawsTheLog() async throws {
        let log = WireLog()
        serve(log) { _, _ in (503, "{}") }
        let outbox = try OutboxQueue(inMemory: true)
        let store = MoodStore(repo: MoodRepository(api: undoAPI(), outbox: outbox))
        _ = await store.log(score: 2, tags: [], note: nil)
        let row = try #require(store.entries.first { $0.id.hasPrefix("local-") })
        #expect(await outbox.snapshot.map(\.kind) == [.logMood])

        _ = await store.delete(row)

        #expect(await outbox.snapshot.isEmpty)
    }

    // MARK: Replay

    private func replay(_ outbox: OutboxQueue) -> OutboxReplayService {
        let api = undoAPI()
        return OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox)
        )
    }

    @Test("a create that may already be on the server is kept; the delete follows it to the server id")
    func deleteChainsBehindAnUnconfirmedCreate() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let local = HealthLog.Measurement(id: "local-A", kind: .weight, recordedAt: threeDaysAgo, value: .scalar(720))
        // Sent before, answer never came: the server may hold it already.
        try await outbox.enqueue(.init(
            kind: .createMeasurement,
            payload: JSONEncoder.hlDefault.encode(local),
            idempotencyKey: "create-A",
            clientEntityId: "local-A",
            lastError: "unconfirmed:since=\(Int(Date().timeIntervalSince1970))"
        ))
        let offline = WireLog()
        serve(offline) { _, _ in (503, "{}") }
        try? await MeasurementsRepository(api: undoAPI(), outbox: outbox).delete(id: "local-A")
        #expect(await outbox.snapshot.map(\.kind) == [.createMeasurement, .deleteMeasurement])

        let log = WireLog()
        serve(log) { method, _ in method == "POST" ? (200, Self.created) : (200, "{}") }
        await replay(outbox).runOnce()

        #expect(log.writes.map(\.path) == ["/api/measurements", "/api/measurements/srv-1"])
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("update path: a create and a delete queued by an older build (no entity stamp) reach the server id")
    func olderBuildRowsResolveInThePass() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let local = HealthLog.Measurement(id: "local-B", kind: .weight, recordedAt: threeDaysAgo, value: .scalar(720))
        try await outbox.enqueue(.init(
            kind: .createMeasurement, payload: JSONEncoder.hlDefault.encode(local), idempotencyKey: "create-B"
        ))
        try await outbox.enqueue(.init(
            kind: .deleteMeasurement,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.DeleteMeasurement(id: "local-B")),
            idempotencyKey: "delete-B"
        ))

        let log = WireLog()
        serve(log) { method, _ in method == "POST" ? (200, Self.created) : (200, "{}") }
        await replay(outbox).runOnce()

        #expect(log.writes.map(\.path) == ["/api/measurements", "/api/measurements/srv-1"], "no DELETE on local-B")
        #expect(await outbox.snapshot.isEmpty)
    }
}

// swiftlint:enable force_unwrapping file_length
