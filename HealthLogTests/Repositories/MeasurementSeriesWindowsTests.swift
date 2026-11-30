import Foundation
@testable import HealthLog
import Testing

/// Review finding 9b: the two places that invalidate a series after a write
/// named different lists of windows, and neither named 3650, the "All" range.
/// A reading logged with the chart on "All" stayed away until the cache row
/// aged out. Both now take their keys from ``MeasurementSeriesWindows``, and
/// the read caches no window outside it.
@Suite("Measurement series windows: one list for the cache and its invalidation")
struct MeasurementSeriesWindowsTests {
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

    /// Answers every series read and counts them; writes answer empty.
    private final class CountingAPI: APIClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var seriesReads: Int {
            lock.withLock { count }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if let empty = EmptyResponse() as? T { return empty }
            if request.path == MeasurementSeriesBatcher.path { lock.withLock { count += 1 } }
            let json = #"{"kind":"weight","unit":"kg","points":[],"stats":{"mean":0,"min":0,"max":0,"stdDev":0,"count":0}}"#
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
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

    /// Puts a row under every window of `kind` and returns the keys.
    private func seed(_ cache: SWRCache, kind: MetricKind) async throws -> [CacheKey] {
        let keys = MeasurementSeriesWindows.all.map { CacheKey.measurementSeries(kind: kind, days: $0) }
        for key in keys {
            try await cache.write(key, payload: Data("{}".utf8))
        }
        return keys
    }

    private func survivors(_ keys: [CacheKey], in cache: SWRCache) async -> [String] {
        var left: [String] = []
        for key in keys where await cache.readPayload(key) != nil {
            left.append(key.canonicalString)
        }
        return left
    }

    @Test("every range of the charts is a cached window, All included")
    func chartRangesAreWindows() {
        let ranges = ChartDetailStore.Range.allCases.map(\.rawValue)
        #expect(Set(ranges) == Set(MeasurementSeriesWindows.chartRanges), "a new chart range needs its window here")
        #expect(ranges.allSatisfy(MeasurementSeriesWindows.isCached))
        #expect(MeasurementSeriesWindows.isCached(ChartDetailStore.Range.all.rawValue))
        #expect(MeasurementSeriesWindows.isCached(3650))
        #expect(MeasurementSeriesWindows.keys(for: .weight).count == MeasurementSeriesWindows.all.count)
    }

    @Test("a write of one kind drops its series under every window, All included")
    func writeOfAKindInvalidatesAll() async throws {
        let fixture = try makeFixture()
        let keys = try await seed(fixture.cache, kind: .weight)
        let other = try await seed(fixture.cache, kind: .pulse)

        await fixture.repo.invalidateAfterWrite(kind: .weight)

        #expect(await survivors(keys, in: fixture.cache).isEmpty, "a window that survives a write shows the old series")
        #expect(await survivors(other, in: fixture.cache).count == other.count, "another kind is left alone")
    }

    @Test("a write without a kind (a delete by id) drops All for every kind")
    func writeWithoutKindInvalidatesAll() async throws {
        let fixture = try makeFixture()
        let keys = try await seed(fixture.cache, kind: .weight) + seed(fixture.cache, kind: .sleep)

        try await fixture.repo.deleteByExternalIDs(["hk-1"])

        #expect(await survivors(keys, in: fixture.cache).isEmpty)
    }

    @Test("the invalidation matrix names the same windows as the repository")
    func matrixNamesEveryWindow() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let affected = Set(
            MutationKind.measurementChange(kind: .weight)
                .affectedKeys(profileTimeZone: zone)
                .map(\.canonicalString)
        )
        for key in MeasurementSeriesWindows.keys(for: .weight) {
            #expect(affected.contains(key.canonicalString), "\(key.canonicalString) is missing from the matrix")
        }
        #expect(affected.contains(CacheKey.measurementSeries(kind: .weight, days: 3650).canonicalString))
    }

    @Test("a window no write would invalidate is not cached at all")
    func unknownWindowIsNotCached() async throws {
        let fixture = try makeFixture()
        #expect(!MeasurementSeriesWindows.isCached(45))

        _ = try await fixture.repo.series(kind: .weight, days: 45)
        _ = try await fixture.repo.series(kind: .weight, days: 45)
        #expect(fixture.api.seriesReads == 2, "an uncached window is read from the server each time")
        #expect(await fixture.cache.readPayload(.measurementSeries(kind: .weight, days: 45)) == nil)

        _ = try await fixture.repo.series(kind: .weight, days: 3650)
        // The write-through runs beside the read; wait for the row.
        let all = CacheKey.measurementSeries(kind: .weight, days: 3650)
        for _ in 0 ..< 2000 where await fixture.cache.readPayload(all) == nil {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await fixture.cache.readPayload(all) != nil, "All is cached like every other range")
        _ = try await fixture.repo.series(kind: .weight, days: 3650)
        #expect(fixture.api.seriesReads == 3, "the second read of All comes from the cache")
    }
}
