import Foundation
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping force_try

/// The Insights score head paints from the cache on its first frame (Alex,
/// 13.12.: the rings stood a moment after the page).
///
/// The rings read `DerivedInsightsStore.metrics`, which stayed empty until the
/// overview's first `load()` came back. The launch now restores today's cached
/// grid (`restoreFromCache`, a disk read): the head has its tiles before the
/// page opens, without a request, and the overview's own load serves the same
/// row, so no value changes under the reader.
@MainActor
@Suite("DerivedInsightsStore paints the score head from the cache", .serialized, .mockURLSession)
struct DerivedInsightsCacheFirstTests {
    private struct StubReach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in c.yield(online)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.1",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func envelope(_ id: String, score: Int, fresh: Bool? = nil) -> String {
        let freshField = fresh.map { #","fresh":\#($0),"asOfDay":"2026-12-12""# } ?? ""
        return #"""
        "\#(id)":{"metric":"\#(id)","status":"ok","value":{"score":\#(score),"band":"green"\#(freshField)},
          "coverage":{"requiredInputs":5,"presentInputs":5,"historyDays":21,"missing":[]},
          "confidence":{"score":78,"band":"high"},
          "provenance":{"inputs":["RESTING_HEART_RATE"],"source":"DAY","windowDays":30,
                        "computedAt":"2026-12-13T06:00:00+01:00"},
          "reason":null,"revalidating":false}
        """#
    }

    private static func gridJSON(readiness: Int, sleep: Int, fresh: Bool? = nil) -> String {
        #"{"metrics":{\#(envelope("READINESS", score: readiness, fresh: fresh)),\#(envelope("SLEEP_SCORE", score: sleep, fresh: fresh))}}"#
    }

    private static func grid(readiness: Int, sleep: Int, fresh: Bool? = nil) -> DerivedBatchResponse {
        let json = gridJSON(readiness: readiness, sleep: sleep, fresh: fresh)
        return try! JSONDecoder.hlDefault.decode(DerivedBatchResponse.self, from: Data(json.utf8))
    }

    private static let todaysKey = DerivedMetricsRepository.batchKey(
        tokens: DerivedMetricsRepository.batchTokens(DerivedInsightsStore.surfacedMetrics),
        day: BerlinDayKey.string()
    )

    /// The server's answer when it has today's scores.
    private static let todaysAnswer = #"{"data":\#(gridJSON(readiness: 64, sleep: 77, fresh: true)),"error":null}"#

    private struct Rig {
        let store: DerivedInsightsStore
        let repo: DerivedMetricsRepository
        let swr: SWRCoordinator
        let calls: CallCount
    }

    /// A store over a fresh in-memory cache holding `rows` (each written
    /// `age` seconds ago), with a server that answers every batch read with
    /// `body` (by default other scores, so a request would show).
    private func makeRig(
        rows: [(day: String, grid: DerivedBatchResponse)],
        online: Bool = true,
        age: TimeInterval = 0,
        body: String = #"{"data":{"metrics":{\#(Self.envelope("READINESS", score: 11))}},"error":null}"#
    ) async throws -> Rig {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: StubReach(online: online))
        for row in rows {
            let key = DerivedMetricsRepository.batchKey(
                tokens: DerivedMetricsRepository.batchTokens(DerivedInsightsStore.surfacedMetrics),
                day: row.day
            )
            if age == 0 {
                await swr.writeThrough(key, value: row.grid)
            } else {
                try await cache.write(key, payload: JSONEncoder.hlDefault.encode(row.grid), at: Date().addingTimeInterval(-age))
            }
        }
        let calls = CallCount()
        MockURLProtocol.install { req in
            if req.url?.path.contains("/api/insights/derived") == true { calls.bump() }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let repo = DerivedMetricsRepository(api: makeAPI(), swr: swr)
        return Rig(store: DerivedInsightsStore(repo: repo), repo: repo, swr: swr, calls: calls)
    }

    private func tone(_ store: DerivedInsightsStore, _ metric: String) -> HLScoreRingTone? {
        store.metrics.first { $0.metric == metric }.map(WellnessScorePresentation.ringTone)
    }

    private func headTiles(_ store: DerivedInsightsStore) -> [String] {
        InsightsScoreHead.tiles(metrics: store.metrics, healthScore: nil).map(\.id)
    }

    @Test("today's cached grid gives the head its rings before any load, without a request")
    func restorePaintsWithoutNetwork() async throws {
        let rig = try await makeRig(rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81))], online: false)
        #expect(headTiles(rig.store).isEmpty, "nothing is held before the restore")

        await rig.store.restoreFromCache()

        #expect(headTiles(rig.store) == ["READINESS", "SLEEP_SCORE"])
        #expect(rig.store.presentable.first { $0.metric == "READINESS" }?.value?.score == 72)
        #expect(rig.store.hasLoaded == false, "the overview still runs its one load")
        #expect(rig.calls.value == 0)
    }

    @Test("a young, complete row of today answers the overview's load: same values, no request")
    func loadAfterRestoreDoesNotFlicker() async throws {
        let rig = try await makeRig(rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81))])
        await rig.store.restoreFromCache()
        let painted = rig.store.metrics.sorted { $0.metric < $1.metric }

        await rig.store.load()

        #expect(rig.store.metrics.sorted { $0.metric < $1.metric } == painted)
        #expect(rig.store.hasLoaded)
        #expect(rig.calls.value == 0, "a young row of today with today's scores answers the load")
    }

    // MARK: - wo-173: the morning's answer does not stand all day

    @Test("a row whose scores rest on an earlier day is read again, and the tiles leave 'not from today'")
    func notTodayRowIsReadAgain() async throws {
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: false))],
            body: Self.todaysAnswer
        )
        await rig.store.load()
        #expect(rig.calls.value == 1)
        #expect(tone(rig.store, "READINESS") != .notToday)
        #expect(tone(rig.store, "SLEEP_SCORE") != .notToday)
        #expect(rig.store.metrics.first { $0.metric == "SLEEP_SCORE" }?.value?.score == 77)

        // Today's answer now stands for the TTL: the next load asks nothing.
        await rig.store.load()
        #expect(rig.calls.value == 1)
    }

    @Test("an empty score counts as waiting for today")
    func emptyScoreIsReadAgain() async throws {
        let noNight = #"""
        "SLEEP_SCORE":{"metric":"SLEEP_SCORE","status":"insufficient","value":null,
          "coverage":{"requiredInputs":1,"presentInputs":0,"historyDays":0,"missing":[]},
          "confidence":null,
          "provenance":{"inputs":[],"source":"none","windowDays":0,"computedAt":"2026-12-13T06:00:00+01:00"},
          "reason":"no_night"}
        """#
        let json = #"{"metrics":{\#(Self.envelope("READINESS", score: 70)),\#(noNight)}}"#
        let waiting = try JSONDecoder.hlDefault.decode(DerivedBatchResponse.self, from: Data(json.utf8))
        #expect(waiting.isEmptyAnswer)
        #expect(!Self.grid(readiness: 70, sleep: 80).isEmptyAnswer)
        #expect(!Self.grid(readiness: 70, sleep: 80, fresh: true).isEmptyAnswer)

        let rig = try await makeRig(rows: [(BerlinDayKey.string(), waiting)], body: Self.todaysAnswer)
        await rig.store.load()
        #expect(rig.calls.value == 1)
    }

    @Test("pull to refresh asks the server once, even over a young row of today")
    func pullToRefreshForces() async throws {
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: true))],
            body: Self.todaysAnswer
        )
        await rig.store.load()
        #expect(rig.calls.value == 0)
        await rig.store.refresh()
        #expect(rig.calls.value == 1)
        #expect(rig.store.metrics.first { $0.metric == "READINESS" }?.value?.score == 64)
    }

    @Test("a row older than the TTL is read again while the restored tiles stand")
    func agedRowIsReadAgainWithoutFlicker() async throws {
        #expect(CacheKey.derivedBatch(token: "X", day: "2026-12-17").staleAfter == 10 * 60)
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: true))],
            age: 11 * 60,
            body: Self.todaysAnswer
        )
        await rig.store.restoreFromCache()
        #expect(rig.store.launchRevalidation == nil, "a complete row does not read at launch")
        #expect(rig.calls.value == 0)
        let painted = rig.store.metrics

        // Observe every value the tiles see during the load: only the painted
        // grid and the answer, never an empty in-between.
        let seen = Seen()
        let store = rig.store
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                seen.grids.append(store.metrics)
                await Task.yield()
            }
        }
        await rig.store.load()
        watcher.cancel()
        _ = await watcher.value

        #expect(rig.calls.value == 1)
        #expect(rig.store.metrics.first { $0.metric == "READINESS" }?.value?.score == 64)
        #expect(seen.grids.allSatisfy { !$0.isEmpty }, "the tiles never go blank")
        #expect(seen.grids.allSatisfy { $0 == painted || $0 == rig.store.metrics })
    }

    @Test("a failed read keeps the painted tiles")
    func failedReadKeepsTiles() async throws {
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: false))],
            body: "not json"
        )
        await rig.store.restoreFromCache()
        await rig.store.launchRevalidation?.value
        await rig.store.load(force: true)
        #expect(rig.store.metrics.first { $0.metric == "READINESS" }?.value?.score == 72)
    }

    @Test("a HealthKit delivery drops today's rows, once")
    func syncInvalidatesTodaysRow() async throws {
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: true))],
            body: Self.todaysAnswer
        )
        let stamped = CallCount()
        let sink = AppContainer.makeHealthKitDeliverySink(
            syncStamp: { _, _ in stamped.bump() },
            derivedMetrics: rig.repo
        )
        let epoch = DataChangeEpoch.current
        await sink(Date(), "user")
        #expect(stamped.value == 1)
        #expect(await rig.swr.peek(Self.todaysKey, as: DerivedBatchResponse.self) == nil)
        #expect(DataChangeEpoch.current != epoch, "the overview loads again on its next appearance")

        // A second accepted chunk finds nothing stored and drops nothing.
        await sink(Date(), "user")
        #expect(stamped.value == 2)

        await rig.store.load()
        #expect(rig.calls.value == 1, "the next load asks the server")
    }

    @Test("update path: an older build's 'not from today' row of today is read again at the first launch")
    func olderBuildsWaitingRowIsReadAgainAtLaunch() async throws {
        // Written by the old build hours ago, which kept it for 24 hours.
        let rig = try await makeRig(
            rows: [(BerlinDayKey.string(), Self.grid(readiness: 72, sleep: 81, fresh: false))],
            age: 3 * 60,
            body: Self.todaysAnswer
        )
        await rig.store.restoreFromCache()
        #expect(tone(rig.store, "READINESS") == .notToday, "the restore paints the stored picture first")
        await rig.store.launchRevalidation?.value
        #expect(rig.calls.value == 1)
        #expect(tone(rig.store, "READINESS") != .notToday)
        #expect(tone(rig.store, "SLEEP_SCORE") != .notToday)
    }

    @Test("a row of an earlier day never paints as today's")
    func yesterdayIsNotRestored() async throws {
        let rig = try await makeRig(rows: [("2000-01-01", Self.grid(readiness: 72, sleep: 81))])
        await rig.store.restoreFromCache()
        #expect(rig.store.metrics.isEmpty)
        #expect(rig.calls.value == 0)
    }

    @Test("a restore after a load keeps the load's answer")
    func restoreAfterLoadIsANoOp() async throws {
        let rig = try await makeRig(rows: [])
        await rig.store.load()
        #expect(rig.calls.value == 1)
        let loaded = rig.store.metrics
        await rig.swr.writeThrough(
            DerivedMetricsRepository.batchKey(
                tokens: DerivedMetricsRepository.batchTokens(DerivedInsightsStore.surfacedMetrics),
                day: BerlinDayKey.string()
            ),
            value: Self.grid(readiness: 50, sleep: 50)
        )
        await rig.store.restoreFromCache()
        #expect(rig.store.metrics == loaded)
    }

    @Test("logout forgets the load, so the next account's overview loads again")
    func logoutResetsLoaded() async throws {
        let rig = try await makeRig(rows: [])
        await rig.store.load()
        rig.store.clearOnLogout()
        #expect(rig.store.hasLoaded == false)
        #expect(rig.store.metrics.isEmpty)
    }

    /// What the tiles held at each turn of the main actor.
    @MainActor
    private final class Seen {
        var grids: [[DerivedMetricDTO]] = []
    }

    /// Counts the derived reads; the mock handler runs off the actor.
    private final class CallCount: Sendable {
        private let count = Mutex(0)
        var value: Int {
            count.withLock { $0 }
        }

        func bump() {
            count.withLock { $0 += 1 }
        }
    }
}
