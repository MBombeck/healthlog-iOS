import Foundation
@testable import HealthLog
import SwiftData
import Synchronization
import Testing

/// A keychain that counts how often the outbox key was read.
final class KeyReadCountingKeychain: KeychainStoring, Sendable {
    private struct State {
        var items: [String: Data] = [:]
        var reads = 0
    }

    private let state = Mutex(State())

    var reads: Int {
        state.withLock { $0.reads }
    }

    func resetReads() {
        state.withLock { $0.reads = 0 }
    }

    func setString(_ value: String, forKey key: String) throws {
        try setData(Data(value.utf8), forKey: key)
    }

    func getString(forKey key: String) -> String? {
        getData(forKey: key).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func setData(_ data: Data, forKey key: String) throws {
        state.withLock { $0.items[key] = data }
    }

    func getData(forKey key: String) -> Data? {
        guard case let .found(data) = readData(forKey: key) else { return nil }
        return data
    }

    func readData(forKey key: String) -> KeychainRead {
        state.withLock { state in
            state.reads += 1
            return state.items[key].map(KeychainRead.found) ?? .missing
        }
    }

    func remove(forKey key: String) throws {
        state.withLock { $0.items[key] = nil }
    }

    func removeAll() throws {
        state.withLock { $0.items.removeAll() }
    }
}

/// The last list a `changes` listener was handed.
final class OutboxListenerLog: Sendable {
    private let state = Mutex<(latest: [OutboxQueue.Operation]?, count: Int)>((nil, 0))

    var latest: [OutboxQueue.Operation]? {
        state.withLock { $0.latest }
    }

    var deliveries: Int {
        state.withLock { $0.count }
    }

    func record(_ ops: [OutboxQueue.Operation]) {
        state.withLock {
            $0.latest = ops
            $0.count += 1
        }
    }
}

/// **A backlog costs the outbox linear work, not quadratic.**
///
/// Every change used to re-read the whole queue, and every re-read asked the
/// keychain for the key once per row. Working off N rows (a `markDelivered`
/// and a `remove` each) therefore cost about N x N keychain reads: 2500 at 50
/// rows, a million at 1000. Now a snapshot reads the key once, nobody
/// listening means nothing is read, and a removal or a delivered stamp is
/// applied to what the listeners already hold.
@Suite("Outbox: Rückstau kostet linear, nicht quadratisch", .serialized, .isolatedSkipRegister, .mockURLSession)
struct OutboxReadCostTests {
    private static let account = "outbox-read-cost-test"
    private static let rows = 50

    private struct Rig {
        let queue: OutboxQueue
        let keychain: KeyReadCountingKeychain
        let container: ModelContainer
    }

    private func rig() async throws -> Rig {
        let container = try OutboxStore.makeInMemory()
        let keychain = KeyReadCountingKeychain()
        let queue = WAFixture.queue(on: container)
        await queue.useCipher(OutboxPayloadCipher(keychain: keychain, keyAccount: Self.account))
        return Rig(queue: queue, keychain: keychain, container: container)
    }

    private func enqueueIntakes(_ queue: OutboxQueue, count: Int) async throws {
        for index in 0 ..< count {
            let body = MedicationsRepository.IntakeUpdate(
                intakeId: "intake-\(index)",
                status: "TAKEN",
                takenAt: WAFixture.takenAt
            )
            try await queue.enqueue(.init(
                kind: .takeMedication,
                payload: JSONEncoder.hlDefault.encode(body),
                idempotencyKey: "cost-\(index)"
            ))
        }
    }

    private func listen(to queue: OutboxQueue) async -> (OutboxListenerLog, Task<Void, Never>) {
        let log = OutboxListenerLog()
        let stream = await queue.changes
        let task = Task {
            for await ops in stream {
                log.record(ops)
            }
        }
        await waUntil("the listener got its first list") { log.deliveries > 0 }
        return (log, task)
    }

    @Test("a snapshot over 50 rows reads the key once")
    func snapshotReadsTheKeyOnce() async throws {
        let setup = try await rig()
        try await enqueueIntakes(setup.queue, count: Self.rows)
        setup.keychain.resetReads()

        let rows = await setup.queue.snapshot
        #expect(rows.count == Self.rows)
        #expect(setup.keychain.reads == 1)
    }

    @Test("changes nobody listens to read nothing")
    func unobservedChangesReadNothing() async throws {
        let setup = try await rig()
        try await enqueueIntakes(setup.queue, count: Self.rows)
        let ids = await setup.queue.snapshot.map(\.id)
        setup.keychain.resetReads()

        for id in ids {
            try await setup.queue.markDelivered(id: id)
            try await setup.queue.remove(id: id)
        }
        #expect(setup.keychain.reads == 0)
        #expect(await setup.queue.snapshot.isEmpty)
    }

    @Test("a replay over 50 rows with a listener stays under a linear bound, and the listener ends right")
    func replayWithListenerIsLinear() async throws {
        let setup = try await rig()
        try await enqueueIntakes(setup.queue, count: Self.rows)
        let (log, listener) = await listen(to: setup.queue)
        defer { listener.cancel() }
        MockURLProtocol.install { req in WAFixture.reply(req, 201, WAFixture.intakeLogged) }
        setup.keychain.resetReads()

        let started = ContinuousClock.now
        await WAFixture.replay(outbox: setup.queue).runOnce()
        let elapsed = ContinuousClock.now - started

        let reads = setup.keychain.reads
        print("OutboxReadCostTests: replay of \(Self.rows) rows, keychain reads \(reads), \(elapsed)")
        #expect(await setup.queue.snapshot.isEmpty)
        // 2 x N full re-reads at one read per row each were about 2500 here.
        #expect(reads <= 4 * Self.rows, "keychain reads: \(reads)")
        await waUntil("the listener saw the queue drain") { log.latest?.isEmpty == true }
    }

    @Test("a delivered stamp and a removal reach the listener without a re-read")
    func deltasReachTheListener() async throws {
        let setup = try await rig()
        try await enqueueIntakes(setup.queue, count: 3)
        let (log, listener) = await listen(to: setup.queue)
        defer { listener.cancel() }
        let first = try #require(await setup.queue.snapshot.first?.id)
        setup.keychain.resetReads()

        try await setup.queue.markDelivered(id: first)
        await waUntil("delivered stamp") { log.latest?.first(where: { $0.id == first })?.delivered == true }
        try await setup.queue.remove(id: first)
        await waUntil("removal") { log.latest?.count == 2 }
        #expect(log.latest?.contains { $0.id == first } == false)
        #expect(setup.keychain.reads == 0)
    }

    @Test("a change to a row the listener never saw falls back to a full read")
    func unknownRowFallsBackToAFullRead() async throws {
        let setup = try await rig()
        try await enqueueIntakes(setup.queue, count: 2)
        let (log, listener) = await listen(to: setup.queue)
        defer { listener.cancel() }

        // A second queue over the same store is the widget process. Its row
        // never reached this queue's listener.
        let widget = WAFixture.queue(on: setup.container)
        await widget.useCipher(OutboxPayloadCipher(keychain: setup.keychain, keyAccount: Self.account))
        try await widget.enqueue(.init(kind: .deleteMood, payload: Data(#"{"id":"mood-1"}"#.utf8)))
        let all = await setup.queue.snapshot
        #expect(all.count == 3)
        let seen = Set(log.latest?.map(\.id) ?? [])
        #expect(seen.count == 2)
        let foreign = try #require(all.first { !seen.contains($0.id) })
        let known = try #require(all.first { seen.contains($0.id) })

        // Removing the foreign row cannot be applied to the listener's list,
        // so it is a full read; removing a known row afterwards is a delta on
        // that fresh list.
        try await setup.queue.remove(id: foreign.id)
        try await setup.queue.remove(id: known.id)
        await waUntil("both removals") { log.latest?.count == 1 }
        #expect(log.latest?.map(\.id) == all.filter { $0.id != foreign.id && $0.id != known.id }.map(\.id))
    }
}
