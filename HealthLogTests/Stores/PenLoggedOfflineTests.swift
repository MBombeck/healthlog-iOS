import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **A pen logged offline is one pen.**
///
/// Its create went out later and nobody told the device the id it got: the
/// next load put the server's row beside the person's own, unopened, and the
/// day the pen was opened never reached the server.
@Suite("A pen logged offline becomes the server's pen")
@MainActor
struct PenLoggedOfflineTests {
    /// The inventory routes of one medication, kept in memory.
    private final class Server: APIClientProtocol, Sendable {
        struct State {
            var rows: [[String: Any]] = []
            var patches: [[String: Any]] = []
            var deleted: [String] = []
            var isDown = false
        }

        private let lock = NSLock()
        private nonisolated(unsafe) var state = State()

        func read<T>(_ body: (inout State) throws -> T) rethrows -> T {
            try lock.withLock { try body(&state) }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let answer: Any = try read { state in
                if state.isDown { throw HLError.offline }
                let last = request.path.split(separator: "/").last.map(String.init) ?? ""
                switch request.method.rawValue {
                case "GET":
                    return ["items": state.rows, "meta": ["total": state.rows.count]] as [String: Any]
                case "POST":
                    var row: [String: Any] = [
                        "id": "srv-\(state.rows.count + 1)", "userId": "u", "medicationId": "m", "state": "SEALED", "unitsTotal": 4
                    ]
                    for key in ["manufacturer", "doseStrength", "purchasedAt", "notes", "containerType"] {
                        row[key] = body[key]
                    }
                    state.rows.append(row)
                    return row
                case "PATCH":
                    state.patches.append(body.merging(["id": last]) { $1 })
                    guard let index = state.rows.firstIndex(where: { $0["id"] as? String == last }) else {
                        throw HLError.server(status: 404, code: nil, message: "")
                    }
                    if let opened = body["markAsFirstUseAt"] { state.rows[index]["firstUseAt"] = opened }
                    if body["markAsUsedUp"] != nil { state.rows[index]["state"] = "USED_UP" }
                    return state.rows[index]
                default:
                    state.deleted.append(last)
                    state.rows.removeAll { $0["id"] as? String == last }
                    return ["id": last, "deleted": true]
                }
            }
            return try JSONDecoder.hlDefault.decode(T.self, from: JSONSerialization.data(withJSONObject: answer))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("unused")
        }
    }

    private struct World {
        let server = Server()
        let outbox: OutboxQueue
        let local: GLP1LocalRepository
        let store: PenInventoryStore
        let replay: OutboxReplayService

        @MainActor
        init() throws {
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "u" })
            local = try GLP1LocalRepository(store: GLP1LocalStore(modelContainer: GLP1LocalStore.makeInMemory()))
            let therapyLog = MedicationTherapyLogRepository(api: server, outbox: outbox)
            store = PenInventoryStore(medicationID: "m", repo: local, serverRepo: therapyLog)
            replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: server, outbox: outbox),
                therapyLogRepo: therapyLog,
                currentUserProvider: { "u" }
            )
        }

        func addPen(at purchased: Date = PenLoggedOfflineTests.bought, opened: Date? = PenLoggedOfflineTests.opened) async {
            await store.add(manufacturer: "Trulicity", doseStrength: "5 mg", dispensedAt: purchased, firstUsedAt: opened, notes: nil)
        }

        func isDown(_ value: Bool) {
            server.read { $0.isDown = value }
        }
    }

    nonisolated static let bought = Date(timeIntervalSince1970: 1_798_000_000.4)
    nonisolated static let opened = Date(timeIntervalSince1970: 1_798_090_000)

    private func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    @Test("one row, with its id, and the server learns when it was opened")
    func offlineWithFirstUse() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        world.isDown(false)
        await world.replay.runOnce()
        #expect(world.server.read { $0.rows.count } == 1)

        await world.store.load()
        #expect(world.store.pens.count == 1)
        let pen = try #require(world.store.pens.first)
        #expect(pen.serverID == "srv-1")
        #expect(pen.firstUsedAt == Self.opened)
        let patches = world.server.read { $0.patches.compactMap { $0["markAsFirstUseAt"] as? String } }
        #expect(patches.count == 1)
        #expect(patches.first?.hasPrefix(String(iso(Self.opened).dropLast())) == true)

        await world.store.load()
        #expect(world.store.pens.count == 1, "a second load changes nothing")
        #expect(world.server.read { $0.patches.count } == 1, "and sends nothing")
    }

    @Test("a pen used up before it was sent is used up on the server")
    func usedUpOffline() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        let id = try #require(world.store.pens.first?.id)
        await world.store.markFinished(id: id)
        world.isDown(false)
        await world.replay.runOnce()
        await world.store.load()
        #expect(world.store.pens.count == 1)
        #expect(world.store.pens.first?.isFinished == true)
        #expect(world.server.read { $0.rows.first?["state"] as? String } == "USED_UP")
    }

    @Test("still waiting to be sent: the pen is left as it is")
    func stillWaiting() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        world.isDown(false)
        await world.store.load()
        #expect(world.store.pens.count == 1)
        #expect(world.store.pens.first?.serverID == nil)
    }

    @Test("deleted while it waits: nothing is ever sent")
    func deletedBeforeTheReplay() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        world.isDown(false)
        let id = try #require(world.store.pens.first?.id)
        await world.store.delete(id: id)
        await world.replay.runOnce()
        await world.store.load()
        #expect(world.server.read { $0.rows.isEmpty })
        #expect(world.store.pens.isEmpty)
    }

    @Test("deleted after it was sent: the server's row goes too")
    func deletedAfterTheReplay() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        world.isDown(false)
        await world.replay.runOnce()
        let id = try #require(world.store.pens.first?.id)
        await world.store.delete(id: id)
        #expect(world.server.read { $0.deleted } == ["srv-1"])
        await world.store.load()
        #expect(world.store.pens.isEmpty)
    }

    @Test("update path: the pair an earlier build left becomes the person's own pen")
    func pairOfAnEarlierBuild() async throws {
        let world = try World()
        world.isDown(true)
        await world.addPen()
        world.isDown(false)
        await world.replay.runOnce()
        // What the old load did: the server's row beside the own one.
        try await world.local.upsertPenFromServer(
            serverID: "srv-1", medicationID: "m", manufacturer: "Trulicity", doseStrength: "5 mg",
            dispensedAt: Self.bought, firstUsedAt: nil, finishedAt: nil, notes: nil
        )
        #expect(try await world.local.pens(medicationID: "m").count == 2)
        await world.store.load()
        #expect(world.store.pens.count == 1)
        #expect(world.store.pens.first?.firstUsedAt == Self.opened)
        #expect(world.store.pens.first?.serverID == "srv-1")
        #expect(world.server.read { $0.patches.count } == 1)
    }

    @Test("two equal pens stay two, whether one waits or both arrived")
    func twoEqualPens() async throws {
        let world = try World()
        await world.addPen(opened: nil)
        world.isDown(true)
        await world.addPen(opened: Self.opened)
        world.isDown(false)
        await world.store.load()
        #expect(world.store.pens.count == 2, "one waits")
        await world.replay.runOnce()
        await world.store.load()
        #expect(world.store.pens.count == 2)
        #expect(Set(world.store.pens.compactMap(\.serverID)) == ["srv-1", "srv-2"])
        #expect(world.store.pens.count(where: { $0.firstUsedAt == nil }) == 1)
    }

    @Test("a waiting change keeps what the device knows until it has landed")
    func waitingChangeIsKept() async throws {
        let world = try World()
        await world.addPen(opened: nil)
        let pen = try #require(world.store.pens.first)
        world.isDown(true)
        await world.store.markFinished(id: pen.id)
        world.isDown(false)
        await world.store.load()
        #expect(world.store.pens.first?.isFinished == true)
    }

    @Test("every row takes at most one entry")
    func matching() {
        let pairs = OfflineEntryMatch.pairs(["a", "a", "b"], ["b", "a"]) { $0 == $1 }
        #expect(pairs == [.init(local: 0, remote: 1), .init(local: 2, remote: 0)])
    }
}
