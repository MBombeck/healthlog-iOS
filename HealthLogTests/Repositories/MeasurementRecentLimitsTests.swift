import Foundation
@testable import HealthLog
import Testing

/// Bughunt #10: the write invalidation named a hand-written list of recent
/// pages. The paired blood-pressure page (`BLOOD_PRESSURE_PAIR`), the 60 of
/// the Vorsorge page and the measurement list's load-more pages were cached
/// but no write dropped them, so "Letzte Messung", the source chips and the
/// list kept a deleted or missed a new reading until the TTL, offline without
/// end. Both sides now take their limits from ``MeasurementRecentLimits``.
@Suite("Measurement recent pages: one list for the cache and its invalidation")
struct MeasurementRecentLimitsTests {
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

    /// Answers every list read with an empty page and counts them.
    private final class CountingAPI: APIClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var listReads: Int {
            lock.withLock { count }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if let empty = EmptyResponse() as? T { return empty }
            if request.path == "/api/measurements" { lock.withLock { count += 1 } }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(#"{"measurements":[]}"#.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.canceled
        }
    }

    private struct Fixture {
        let cache: SWRCache
        let api: CountingAPI
        let repo: MeasurementsRepository
    }

    private func makeFixture() throws -> Fixture {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let api = CountingAPI()
        let repo = try MeasurementsRepository(
            api: api,
            outbox: OutboxQueue(inMemory: true),
            swr: SWRCoordinator(cache: cache, reachability: StubReach())
        )
        return Fixture(cache: cache, api: api, repo: repo)
    }

    private func seed(_ cache: SWRCache, _ keys: [CacheKey]) async throws {
        for key in keys {
            try await cache.write(key, payload: Data("[]".utf8))
        }
    }

    private func survivors(_ keys: [CacheKey], in cache: SWRCache) async -> [String] {
        var left: [String] = []
        for key in keys where await cache.readPayload(key) != nil {
            left.append(key.canonicalString)
        }
        return left
    }

    /// The pages the bughunt named, spelled out: none was dropped before.
    private static let missedPages: [CacheKey] = [
        .measurementsRecentKind(type: "BLOOD_PRESSURE_PAIR", limit: 400),
        .measurementsRecentKind(type: "BLOOD_PRESSURE_PAIR", limit: 2000),
        .measurementsRecentKind(type: "BLOOD_PRESSURE_SYS", limit: 60),
        .measurementsRecent(limit: 2000)
    ]

    @Test("a blood-pressure write drops the paired page and the pages the bughunt named")
    func bloodPressureWriteDropsThePairedPage() async throws {
        let fixture = try makeFixture()
        try await seed(fixture.cache, Self.missedPages)

        await fixture.repo.invalidateAfterWrite(kind: .bloodPressure)

        #expect(await survivors(Self.missedPages, in: fixture.cache).isEmpty, "a page that survives a write shows the old reading")
    }

    @Test("a delete without a kind drops the paired page too")
    func deleteWithoutKindDropsThePairedPage() async throws {
        let fixture = try makeFixture()
        try await seed(fixture.cache, Self.missedPages)

        try await fixture.repo.deleteByExternalIDs(["hk-1"])

        #expect(await survivors(Self.missedPages, in: fixture.cache).isEmpty)
    }

    @Test("every cached recent page of a kind is dropped by a write of that kind")
    func everyCachedPageIsInvalidated() async throws {
        for kind in [MetricKind.bloodPressure, .weight, .glucose, .activeEnergy] {
            let fixture = try makeFixture()
            let keys = MeasurementRecentLimits.kindScopedKeys(for: kind) + MeasurementRecentLimits.recentPageKeys
            #expect(!keys.isEmpty)
            try await seed(fixture.cache, keys)

            await fixture.repo.invalidateAfterWrite(kind: kind)

            #expect(await survivors(keys, in: fixture.cache).isEmpty, "\(kind.rawValue)")
        }
    }

    @Test("a blood-pressure page read after a write asks the server again")
    func bloodPressureReadAfterWriteAsksAgain() async throws {
        let fixture = try makeFixture()
        _ = try await fixture.repo.recent(kind: .bloodPressure, limit: 400)
        let first = fixture.api.listReads
        #expect(first == 2, "one page per half")
        _ = try await fixture.repo.recent(kind: .bloodPressure, limit: 400)
        #expect(fixture.api.listReads == first, "the second read comes from the cache")

        await fixture.repo.invalidateAfterWrite(kind: .bloodPressure)
        _ = try await fixture.repo.recent(kind: .bloodPressure, limit: 400)

        #expect(fixture.api.listReads == first + 2, "the read after the write served the page from before it")
    }

    @Test("every limit the screens ask for is cached; a load-more page is not cached at all")
    @MainActor
    func limitsOfTheScreens() async throws {
        for limit in [7, 50, 60, 400, 2000, MeasurementListScreen.initialPageLimit] {
            #expect(MeasurementRecentLimits.isCached(limit), "\(limit)")
        }
        let wider = MeasurementListScreen.initialPageLimit + MeasurementListScreen.pageStep
        #expect(!MeasurementRecentLimits.isCached(wider))

        let fixture = try makeFixture()
        _ = try await fixture.repo.recent(kind: .weight, limit: wider)
        _ = try await fixture.repo.recent(kind: .weight, limit: wider)
        #expect(fixture.api.listReads == 2, "a page no write would drop is read from the server each time")
        #expect(await fixture.cache.readPayload(.measurementsRecentKind(type: "WEIGHT", limit: wider)) == nil)
    }

    @Test("the invalidation matrix names every cached recent page")
    func matrixNamesEveryPage() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let affected = Set(
            MutationKind.measurementChange(kind: .bloodPressure)
                .affectedKeys(profileTimeZone: zone)
                .map(\.canonicalString)
        )
        let keys = MeasurementRecentLimits.kindScopedKeys(for: .bloodPressure) + MeasurementRecentLimits.recentPageKeys
        for key in keys {
            #expect(affected.contains(key.canonicalString), "\(key.canonicalString) is missing from the matrix")
        }
    }
}
