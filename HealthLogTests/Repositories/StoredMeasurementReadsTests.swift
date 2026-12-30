import Foundation
@testable import HealthLog
import Testing

/// **What a metric page may draw before the server answers (#204).**
///
/// The stored rows come with the moment they were written, by the same
/// routing as the reads that wrote them, and never across a sign-out.
@Suite("Stored measurement reads (#204)")
struct StoredMeasurementReadsTests {
    private struct Online: ReachabilityProviding {
        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.finish() } }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }

    private struct Rig {
        let repo: MeasurementsRepository
        let cache: SWRCache
        let swr: SWRCoordinator
    }

    private static func makeRig() throws -> Rig {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: Online())
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local"),
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: environment, keychain: InMemoryKeychain())
        return try Rig(
            repo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr),
            cache: cache,
            swr: swr
        )
    }

    private static let writtenAt = Date(timeIntervalSince1970: 1_790_000_000)

    private static func series(_ kind: MetricKind) -> MeasurementSeries {
        MeasurementSeries(
            kind: kind,
            points: [SeriesPoint(id: "p", at: writtenAt, value: 71, secondary: nil)],
            stats: SeriesStats(mean: 71, min: 71, max: 71, stdDev: 0, count: 1)
        )
    }

    private static func reading(_ kind: MetricKind) -> HealthLog.Measurement {
        HealthLog.Measurement(id: "m-\(kind.rawValue)", kind: kind, recordedAt: writtenAt, value: .scalar(71))
    }

    @Test("a stored series comes back with the moment it was written")
    func seriesCarriesItsAge() async throws {
        let rig = try Self.makeRig()
        let (repo, cache) = (rig.repo, rig.cache)
        #expect(await repo.storedSeries(kind: .weight, days: 30) == nil)
        try await cache.write(
            .measurementSeries(kind: .weight, days: 30),
            payload: JSONEncoder.hlDefault.encode(Self.series(.weight)),
            at: Self.writtenAt
        )
        let stored = try #require(await repo.storedSeries(kind: .weight, days: 30))
        #expect(stored.updatedAt == Self.writtenAt)
        #expect(stored.value.points.map(\.value) == [71])
        #expect(await repo.storedSeries(kind: .weight, days: 7) == nil, "another range is another row")
        #expect(await repo.storedSeries(kind: .pulse, days: 30) == nil)
    }

    @Test("the stored page is looked up where the read of the kind writes it", arguments: [
        (MetricKind.weight, "WEIGHT"),
        (MetricKind.activeEnergy, "ACTIVE_ENERGY_BURNED:day"),
        (MetricKind.bloodPressure, "BLOOD_PRESSURE_PAIR")
    ])
    func pageFollowsTheRouting(kind: MetricKind, type: String) async throws {
        let rig = try Self.makeRig()
        let (repo, cache) = (rig.repo, rig.cache)
        // A row of another kind on the page is left out, as the read does.
        let rows = [Self.reading(kind), Self.reading(.glucose)]
        try await cache.write(
            .measurementsRecentKind(type: type, limit: 400),
            payload: JSONEncoder.hlDefault.encode(rows),
            at: Self.writtenAt
        )
        let stored = try #require(await repo.storedRecent(kind: kind, limit: 400))
        #expect(stored.value.map(\.kind) == [kind])
        #expect(stored.updatedAt == Self.writtenAt)
        #expect(await repo.storedRecent(kind: kind, limit: 2000) == nil)
    }

    @Test("steps have no page row of their own, only their series")
    func stepsHaveNoPage() async throws {
        let rig = try Self.makeRig()
        let (repo, cache) = (rig.repo, rig.cache)
        try await cache.write(
            .measurementSeries(kind: .steps, days: 3650),
            payload: JSONEncoder.hlDefault.encode(Self.series(.steps)),
            at: Self.writtenAt
        )
        #expect(await repo.storedRecent(kind: .steps, limit: 2000) == nil)
        let series = try #require(await repo.storedSeries(kind: .steps, days: 3650))
        let page = MeasurementsRepository.measurements(fromCumulative: series.value, kind: .steps)
        #expect(page.map(\.kind) == [.steps])
        #expect(page.map(\.recordedAt) == [Self.writtenAt])
    }

    @Test("after a sign-out nothing of the account before is left to draw")
    func signOutLeavesNothing() async throws {
        let rig = try Self.makeRig()
        let (repo, cache) = (rig.repo, rig.cache)
        try await cache.write(
            .measurementSeries(kind: .weight, days: 30),
            payload: JSONEncoder.hlDefault.encode(Self.series(.weight))
        )
        try await cache.write(
            .measurementsRecentKind(type: "WEIGHT", limit: 400),
            payload: JSONEncoder.hlDefault.encode([Self.reading(.weight)])
        )
        #expect(await repo.storedSeries(kind: .weight, days: 30) != nil)
        #expect(await repo.storedRecent(kind: .weight, limit: 400) != nil)
        await rig.swr.invalidateAll()
        #expect(await repo.storedSeries(kind: .weight, days: 30) == nil)
        #expect(await repo.storedRecent(kind: .weight, limit: 400) == nil)
    }
}
