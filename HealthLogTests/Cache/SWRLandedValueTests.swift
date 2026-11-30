import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// A revalidation returns its value at once and writes the row on a
/// low-priority task. Until that write finished the key was neither in flight
/// nor readable: a second reader in that moment asked the server again for
/// what had just arrived. Home's two tile passes fell into it on a busy
/// machine and sent every tile series twice (build 334, #204).
///
/// The same row, still on its way, also arrived after an invalidation or a
/// write-through of its key and brought the older value back.
@Suite("SWR — a fetched value answers until its row is written, and never lands after something newer")
struct SWRLandedValueTests {
    private struct Payload: Codable, Equatable, Sendable {
        let value: Int
    }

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

    /// Where a persist waits between its check and its write. It suspends
    /// and blocks no thread: parking the cache actor itself on a semaphore
    /// also parked whoever hopped to it, with the coordinator still held
    /// (SwiftData's executor enqueues with `performBlockAndWait`).
    private actor Gate {
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var opened = false
        private(set) var arrivals = 0

        func wait() async {
            arrivals += 1
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            opened = true
            for waiter in waiters {
                waiter.resume()
            }
            waiters = []
        }
    }

    private final class Counter: Sendable {
        private let count = Mutex(0)

        func next() -> Int {
            count.withLock { value in
                value += 1
                return value
            }
        }

        var value: Int {
            count.withLock { $0 }
        }
    }

    private static let key = CacheKey.measurementSeries(kind: .steps, days: 30)

    /// A coordinator whose rows stay on their way to disk until the gate opens.
    private struct Rig {
        let coordinator: SWRCoordinator
        let cache: SWRCache
        let gate: Gate
    }

    private func makeRig() async throws -> Rig {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach())
        let gate = Gate()
        await coordinator.setPersistGate { await gate.wait() }
        return Rig(coordinator: coordinator, cache: cache, gate: gate)
    }

    /// Polls until `condition` holds, for at most five seconds.
    private func eventually(_ condition: () async -> Bool) async throws -> Bool {
        for _ in 0 ..< 500 {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    private func read(_ coordinator: SWRCoordinator, fetches: Counter, force: Bool = false) async throws -> Payload {
        try await coordinator.fetchCachingFirst(Self.key, decoding: Payload.self, forceRevalidate: force) {
            Payload(value: fetches.next())
        }
    }

    /// The persist of the first fetch stands at the gate, past its check.
    private func waitForPersistAtGate(_ gate: Gate) async throws {
        #expect(try await eventually { await gate.arrivals > 0 }, "the persist never reached the gate")
    }

    @Test("a second read is answered by the fetch whose row is still on its way to disk")
    func secondReadIsAnsweredWithoutTheServer() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, cache = rig.cache, gate = rig.gate
        let fetches = Counter()

        let first = try await read(coordinator, fetches: fetches)
        let second = try await read(coordinator, fetches: fetches)

        #expect(second == first)
        #expect(fetches.value == 1, "the second read went to the server")
        let unwritten: Cached<Payload>? = await cache.read(Self.key, as: Payload.self)
        #expect(unwritten == nil, "the row was not held back, the test proves nothing")

        await gate.open()
        await coordinator.drainPendingWrites()
        let onDisk: Cached<Payload>? = await cache.read(Self.key, as: Payload.self)
        #expect(onDisk?.value == first)
        #expect(await coordinator.landedRow(Self.key, as: Payload.self) == nil, "the written row takes over")
        #expect(try await read(coordinator, fetches: fetches) == first)
        #expect(fetches.value == 1)
    }

    @Test("the observe ladder shows it as the cached and the fresh value, without the server")
    func observeIsAnsweredWithoutTheServer() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, gate = rig.gate
        let fetches = Counter()

        let first = try await read(coordinator, fetches: fetches)
        var seen: [Payload] = []
        for await state in await coordinator.observe(Self.key, decoding: Payload.self, fetch: {
            Payload(value: fetches.next())
        }) {
            switch state {
            case let .cached(value, _), let .fresh(value): seen.append(value)
            default: break
            }
        }

        #expect(seen == [first, first])
        #expect(fetches.value == 1, "the ladder went to the server")
        await gate.open()
    }

    @Test("a forced read still goes to the server")
    func forcedReadGoesToTheServer() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, gate = rig.gate
        let fetches = Counter()

        _ = try await read(coordinator, fetches: fetches)
        let forced = try await read(coordinator, fetches: fetches, force: true)

        #expect(forced == Payload(value: 2))
        #expect(fetches.value == 2)
        await gate.open()
    }

    @Test("after an invalidation of the key the next read goes to the server and the older row stays away")
    func invalidationWinsOverTheRowOnItsWay() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, cache = rig.cache, gate = rig.gate
        let fetches = Counter()

        _ = try await read(coordinator, fetches: fetches)
        try await waitForPersistAtGate(gate)
        let invalidation = Task { await coordinator.invalidate([Self.key]) }
        // The invalidation drops the fetched value first, then waits for the
        // row that is already on its way.
        let dropped = try await eventually { await coordinator.landedRow(Self.key, as: Payload.self) == nil }
        #expect(dropped, "the fetched value is still held")
        await gate.open()
        await invalidation.value
        await coordinator.drainPendingWrites()

        let onDisk: Cached<Payload>? = await cache.read(Self.key, as: Payload.self)
        #expect(onDisk == nil, "the invalidated row is back")
        #expect(try await read(coordinator, fetches: fetches) == Payload(value: 2))
    }

    @Test("a write-through of the key stays on disk when the older row arrives")
    func writeThroughWinsOverTheRowOnItsWay() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, cache = rig.cache, gate = rig.gate
        let fetches = Counter()

        _ = try await read(coordinator, fetches: fetches)
        try await waitForPersistAtGate(gate)
        let write = Task { await coordinator.writeThrough(Self.key, value: Payload(value: 99)) }
        let dropped = try await eventually { await coordinator.landedRow(Self.key, as: Payload.self) == nil }
        #expect(dropped, "the fetched value is still held")
        await gate.open()
        await write.value
        await coordinator.drainPendingWrites()

        let onDisk: Cached<Payload>? = await cache.read(Self.key, as: Payload.self)
        #expect(onDisk?.value == Payload(value: 99), "the older row replaced the written value")
        #expect(try await read(coordinator, fetches: fetches) == Payload(value: 99))
        #expect(fetches.value == 1)
    }

    @Test("a persist that has not started drops itself after an invalidation")
    func unstartedPersistDropsItself() async throws {
        let coordinator = try await makeRig().coordinator
        #expect(await coordinator.persistIsCurrent(epoch: 0, hash: Self.key.persistentHash, generation: 0))
        await coordinator.bumpWriteGeneration(Self.key)
        #expect(await coordinator.persistIsCurrent(epoch: 0, hash: Self.key.persistentHash, generation: 0) == false)
    }

    @Test("the session fence drops the fetched value and the row on its way")
    func sessionFenceDropsIt() async throws {
        let rig = try await makeRig()
        let coordinator = rig.coordinator, cache = rig.cache, gate = rig.gate
        let fetches = Counter()

        _ = try await read(coordinator, fetches: fetches)
        try await waitForPersistAtGate(gate)
        let fence = Task { await coordinator.invalidateAll() }
        let dropped = try await eventually { await coordinator.landedRow(Self.key, as: Payload.self) == nil }
        #expect(dropped, "the fetched value is still held")
        await gate.open()
        await fence.value

        let onDisk: Cached<Payload>? = await cache.read(Self.key, as: Payload.self)
        #expect(onDisk == nil, "a row of the fenced session is on disk")
    }

    /// Without a gate, as the app runs it: of many keys read twice in a row,
    /// none goes to the server a second time.
    @Test("reading many keys twice in a row asks the server once per key")
    func backToBackReadsAskOnce() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach())
        let fetches = Counter()
        let keys = (1 ... 300).map { CacheKey.measurementSeries(kind: .steps, days: $0) }

        for key in keys {
            for _ in 0 ..< 2 {
                _ = try await coordinator.fetchCachingFirst(key, decoding: Payload.self) {
                    Payload(value: fetches.next())
                }
            }
        }

        #expect(fetches.value == keys.count)
    }
}
