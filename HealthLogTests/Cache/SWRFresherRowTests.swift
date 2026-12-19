import Foundation
@testable import HealthLog
import Testing

/// A reader finds a row missing or stale and then asks the single flight for
/// a value. Between the two it suspends (the disk read, the reachability
/// check); a fetch another reader started and finished in that moment was
/// neither in flight nor seen, and the route went to the server a second
/// time (`medications/intake?scope=today` on a launch, #204).
@Suite("SWR — a value fetched after the row a reader saw answers that reader")
struct SWRFresherRowTests {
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

    private static let key = CacheKey.measurementSeries(kind: .steps, days: 30)

    private func makeRig() throws -> (SWRCoordinator, SWRCache) {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        return (SWRCoordinator(cache: cache, reachability: StubReach()), cache)
    }

    /// One fetch, its row written to disk.
    private func fetchOnce(_ coordinator: SWRCoordinator) async throws -> Payload {
        let value = try await coordinator.fetchCachingFirst(Self.key, decoding: Payload.self) { Payload(value: 7) }
        await coordinator.drainPendingWrites()
        return value
    }

    @Test("a reader that saw no row is answered by the row fetched since")
    func readerWithoutRowIsAnswered() async throws {
        let (coordinator, cache) = try makeRig()
        let fetched = try await fetchOnce(coordinator)
        #expect(await coordinator.landedRow(Self.key, as: Payload.self) == nil, "the row is written, not held")

        let served: Payload? = await coordinator.fresherRow(Self.key, cache: cache, than: nil)
        #expect(served == fetched)
    }

    @Test("a row the reader already saw, or one older, sends it to the server")
    func rowAlreadySeenIsNotServed() async throws {
        let (coordinator, cache) = try makeRig()
        _ = try await fetchOnce(coordinator)

        let served: Payload? = await coordinator.fresherRow(Self.key, cache: cache, than: .now.addingTimeInterval(1))
        #expect(served == nil)
    }

    @Test("an invalidation after the fetch sends the reader to the server")
    func invalidationEndsIt() async throws {
        let (coordinator, cache) = try makeRig()
        _ = try await fetchOnce(coordinator)
        await coordinator.invalidate([Self.key])

        let served: Payload? = await coordinator.fresherRow(Self.key, cache: cache, than: nil)
        #expect(served == nil)
    }

    @Test("a sign-out's purge sends the reader to the server")
    func purgeEndsIt() async throws {
        let (coordinator, cache) = try makeRig()
        _ = try await fetchOnce(coordinator)
        await coordinator.invalidateAll()

        let served: Payload? = await coordinator.fresherRow(Self.key, cache: cache, than: nil)
        #expect(served == nil)
    }
}
