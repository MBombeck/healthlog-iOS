import Foundation
@testable import HealthLog
import Testing

/// Bughunt #22: a GET in flight, a write invalidates its key, and the next
/// reader attached to the old flight: it got the answer from before the
/// write, even with `forceRevalidate`. A write now takes the flight out of the
/// single-flight registry (without cancelling it), so the next reader asks
/// the server itself.
@Suite("SWR — a write detaches the flight from before it")
struct SWRInvalidateDetachesFlightTests {
    private struct Payload: Codable, Equatable, Sendable {
        let id: String
    }

    private final class StubReach: ReachabilityProviding, @unchecked Sendable {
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

    private actor Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var opened = false
        private(set) var waiting = 0

        func wait() async {
            if opened { return }
            waiting += 1
            await withCheckedContinuation { continuations.append($0) }
        }

        func open() {
            opened = true
            for continuation in continuations {
                continuation.resume()
            }
            continuations.removeAll()
        }
    }

    private actor Counter {
        private(set) var value = 0
        func next() -> Int {
            value += 1
            return value
        }
    }

    private func waitUntilWaiting(_ gate: Gate, count: Int = 1) async {
        for _ in 0 ..< 400 where await gate.waiting < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test("a forced read after an invalidate does not get the answer from before it")
    func forcedReadAfterInvalidateAsksAgain() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach())
        let key = CacheKey.measurementsRecentKind(type: "BLOOD_PRESSURE_PAIR", limit: 400)
        let gate = Gate()

        let before = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                await gate.wait()
                return Payload(id: "before-write")
            }
        }
        await waitUntilWaiting(gate)

        await coordinator.invalidate([key])

        let after = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                Payload(id: "after-write")
            }
        }
        // Before the fix the second read hung on the first flight; let it go
        // so the test ends either way.
        try? await Task.sleep(for: .milliseconds(150))
        await gate.open()

        #expect(try await after.value.id == "after-write", "a read after the write attached to the flight before it")
        #expect(try await before.value.id == "before-write", "the old flight still answers its own reader")
    }

    @Test("a write-through detaches the flight too")
    func writeThroughDetachesFlight() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach())
        let key = CacheKey.measurementsRecent(limit: 400)
        let gate = Gate()

        let before = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                await gate.wait()
                return Payload(id: "before-write")
            }
        }
        await waitUntilWaiting(gate)

        await coordinator.writeThrough(key, value: Payload(id: "written"))

        let after = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                Payload(id: "after-write")
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
        await gate.open()

        #expect(try await after.value.id == "after-write")
        _ = try await before.value
    }

    @Test("the old flight ending does not clear the newer flight of the same key")
    func oldFlightKeepsNewFlightRegistered() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let coordinator = SWRCoordinator(cache: cache, reachability: StubReach())
        let key = CacheKey.measurementsRecent(limit: 50)
        let oldGate = Gate()
        let newGate = Gate()
        let fetches = Counter()

        let old = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                _ = await fetches.next()
                await oldGate.wait()
                return Payload(id: "old")
            }
        }
        await waitUntilWaiting(oldGate)
        await coordinator.invalidate([key])

        let new = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                _ = await fetches.next()
                await newGate.wait()
                return Payload(id: "new")
            }
        }
        await waitUntilWaiting(newGate)

        // The old flight lands while the new one is still out.
        await oldGate.open()
        _ = try await old.value

        // A third reader still collapses into the new flight.
        let third = Task {
            try await coordinator.fetchCachingFirst(key, decoding: Payload.self, forceRevalidate: true) {
                _ = await fetches.next()
                return Payload(id: "third")
            }
        }
        try? await Task.sleep(for: .milliseconds(100))
        await newGate.open()

        #expect(try await third.value.id == "new", "the old flight's end cleared the newer flight")
        #expect(try await new.value.id == "new")
        #expect(await fetches.value == 2)
    }
}
