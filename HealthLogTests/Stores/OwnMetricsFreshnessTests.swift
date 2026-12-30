import Foundation
@testable import HealthLog
import Testing

/// **#369 — "My value" of an own metric is never an old one.** The store
/// feeds the widgets and the Watch, so what it holds has to follow a value
/// logged by Siri and one deleted on the web.
@MainActor
@Suite("Own metrics: what the widgets are fed (#369)")
struct OwnMetricsFreshnessTests {
    private static let now = Date(timeIntervalSince1970: 1_798_030_800)

    private static func stamp(_ daysAgo: Double) -> String {
        ISO8601DateFormatter().string(from: now.addingTimeInterval(-daysAgo * 86400))
    }

    private static func metric(_ value: Double?, daysAgo: Double = 0, count: Int = 1) -> CustomMetricDTO {
        CustomMetricDTO(
            id: "m1", name: "Griffkraft", unit: "kg", decimals: 0,
            latest: value.map { .init(value: $0, unit: "kg", measuredAt: stamp(daysAgo)) }, entryCount: value == nil ? 0 : count
        )
    }

    private static func entry(_ value: Double, daysAgo: Double, id: String? = nil) -> CustomMetricEntryDTO {
        .init(id: id ?? "e\(daysAgo)", customMetricId: "m1", value: value, unit: "kg", measuredAt: stamp(daysAgo))
    }

    private static func store(_ api: ListAPI, swr: SWRCoordinator? = nil) throws -> CustomMetricsStore {
        try CustomMetricsStore(repository: CustomMetricsRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr))
    }

    /// What "My value" shows of the metric.
    private static func shown(_ store: CustomMetricsStore, stored: [WidgetSnapshot.MetricGlance] = []) -> String? {
        WidgetSnapshot.MetricGlance.ownMetrics(store.metrics, loaded: store.entries(for:), stored: stored).first?.formattedValue
    }

    // MARK: Deleted elsewhere

    @Test("A value deleted on the web is gone with the next list, not when its page is opened again")
    func deletedElsewhere() async throws {
        let api = ListAPI(list: [Self.metric(30, daysAgo: 1)])
        let store = try Self.store(api)
        store.seedForTesting(
            metrics: [Self.metric(99, count: 2)], entries: ["m1": [Self.entry(99, daysAgo: 0), Self.entry(30, daysAgo: 1)]]
        )
        #expect(Self.shown(store) == "99")
        await store.load()
        #expect(Self.shown(store) == "30")
        #expect(store.entries(for: "m1").map(\.value) == [30])
        #expect(store.entryTotalByMetric["m1"] == 1)

        await api.answer(with: [Self.metric(nil)])
        await store.load()
        #expect(store.entries(for: "m1").isEmpty)
    }

    @Test("A value still waiting for the server is not taken for a deleted one")
    func waitingStays() async throws {
        let store = try Self.store(ListAPI(list: [Self.metric(30, daysAgo: 1)]))
        store.seedForTesting(
            metrics: [Self.metric(30, daysAgo: 1)],
            entries: ["m1": [Self.entry(31, daysAgo: 0, id: "optimistic-1"), Self.entry(30, daysAgo: 1)]]
        )
        await store.load()
        #expect(Self.shown(store) == "31")
    }

    @Test("A list from the cache deletes nothing: it may be older than the values of the page")
    func cachedListJudgesNothing() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let list = ListCustomMetricsResponse(customMetrics: [Self.metric(30, daysAgo: 1)])
        try await cache.write(.customMetrics, payload: JSONEncoder.hlDefault.encode(list), at: .now)
        let api = ListAPI(list: [])
        let store = try Self.store(api, swr: SWRCoordinator(cache: cache, reachability: Reachability()))
        store.seedForTesting(metrics: [Self.metric(30, daysAgo: 1)], entries: ["m1": [Self.entry(31, daysAgo: 0)]])
        await store.load()
        #expect(await api.reads == 0)
        #expect(Self.shown(store) == "31")
    }

    @Test("A value that came while the list was read is not judged by it")
    func newerPageWins() async throws {
        let api = ListAPI(list: [Self.metric(30, daysAgo: 1)], isHeld: true)
        let store = try Self.store(api)
        let load = Task { await store.load() }
        await api.untilAsked()
        store.seedForTesting(metrics: [Self.metric(30, daysAgo: 1)], entries: ["m1": [Self.entry(31, daysAgo: 0)]])
        await api.release()
        await load.value
        #expect(Self.shown(store) == "31")
    }

    // MARK: A link opened while the list is being read

    @Test("A second load returns with the answer of the first, so a widget's link finds its metric")
    func secondLoadWaits() async throws {
        let api = ListAPI(list: [Self.metric(30)], isHeld: true)
        let store = try Self.store(api)
        let first = Task { await store.load() }
        await api.untilAsked()
        let second = Task {
            await store.load()
            return store.metric(id: "m1") != nil
        }
        await Task.yield()
        await api.release()
        #expect(await second.value)
        await first.value
        #expect(await api.reads == 1, "one read for both")
    }

    @Test("A sign-out lets a waiting load go")
    func signOutReleasesWaiters() async throws {
        let api = ListAPI(list: [Self.metric(30)], isHeld: true)
        let store = try Self.store(api)
        let first = Task { await store.load() }
        await api.untilAsked()
        let second = Task { await store.load() }
        while !store.hasLoadWaiters {
            await Task.yield()
        }
        store.clearOnLogout()
        await second.value
        await api.release()
        await first.value
        #expect(store.metrics.isEmpty, "the answer to the account that left is dropped")
    }

    // MARK: Recorded by Siri or a shortcut

    @Test("A value recorded by Siri reaches the widgets from the server's list")
    func siriOnline() async throws {
        let store = try Self.store(ListAPI(list: [Self.metric(31, count: 2)]))
        store.seedForTesting(metrics: [Self.metric(30, daysAgo: 1)])
        var fed = 0
        store.onMetricsDidChange = { fed += 1 }
        await store.entryWasRecorded(.init(value: 31, measuredAt: Self.stamp(0)), id: OutboxQueue.makeProvisionalEntityID(), metricID: "m1")
        #expect(Self.shown(store) == "31")
        #expect(store.entries(for: "m1").isEmpty, "the list has it, nothing stands in for it")
        #expect(fed == 1)
    }

    @Test("A value Siri queued offline shows at once, also in a process that had no list yet")
    func siriOffline() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let list = ListCustomMetricsResponse(customMetrics: [Self.metric(30, daysAgo: 1)])
        try await cache.write(.customMetrics, payload: JSONEncoder.hlDefault.encode(list), at: .now.addingTimeInterval(-3600))
        let store = try Self.store(ListAPI(list: nil), swr: SWRCoordinator(cache: cache, reachability: Reachability()))
        var fed = 0
        store.onMetricsDidChange = { fed += 1 }
        await store.entryWasRecorded(.init(value: 31, measuredAt: Self.stamp(0)), id: OutboxQueue.makeProvisionalEntityID(), metricID: "m1")
        #expect(Self.shown(store) == "31")
        #expect(fed >= 1)
        #expect(store.entries(for: "m1").first?.isWaitingForServer == true)
    }

    @Test("A backdated value does not replace a newer one")
    func siriBackdated() async throws {
        let store = try Self.store(ListAPI(list: [Self.metric(30)]))
        await store.entryWasRecorded(.init(value: 12, measuredAt: Self.stamp(3)), id: OutboxQueue.makeProvisionalEntityID(), metricID: "m1")
        #expect(Self.shown(store) == "30")
    }

    @Test("In a process without today's doses the Watch still gets the new value, and its doses stay")
    func watchHearsOfItInAColdProcess() {
        let id = WidgetValueChoice.own("m1")
        func own(_ value: String, daysAgo: Double) -> WatchReading {
            WatchReading(
                latest: .init(
                    kindRaw: id, title: "Griffkraft", formattedValue: value, unit: "kg", symbol: "x",
                    recordedAt: Self.now.addingTimeInterval(-daysAgo * 86400)
                ),
                trend: []
            )
        }
        let dose = WatchSnapshot.Dose(
            id: "d", medicationName: "Lisinopril", doseText: "", scheduledAt: Self.now, isTaken: false, isActionable: true,
            isInjection: false
        )
        let known = WatchSnapshot(
            doses: [dose], scheduledCount: 1, takenCount: 0, recentMoodScore: nil, signedIn: true, generatedAt: Self.now,
            ownerHash: "a", extras: .init(personal: [own("30", daysAgo: 1)])
        )
        let link = RecordingWatchLink(before: known)
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.ownerHashProvider = { "a" }
        coordinator.snapshotProvider = { nil }
        coordinator.personalProvider = { _ in [own("31", daysAgo: 0)] }
        coordinator.pushCurrent()
        #expect(link.sent.last?.extras?.personal?.first?.latest.formattedValue == "31")
        #expect(link.sent.last?.doses == [dose])
        coordinator.pushCurrent()
        #expect(link.sent.count == 1, "the same state is not sent twice")
    }

    @Test("The Watch gets the names of the metrics without a reading")
    func namesTravel() throws {
        let weight = WatchReading(
            latest: .init(kindRaw: "weight", title: "x", formattedValue: "72", unit: "kg", symbol: "x", recordedAt: Self.now), trend: []
        )
        let names = try #require(WatchValueKind.withoutReading(in: [weight]))
        #expect(names.contains { $0.id == "sleep" && $0.title == String(localized: MetricKind.sleep.descriptor.title) })
        for left in ["weight", "steps", "mood", MetricKind.unknown.rawValue] {
            #expect(!names.contains { $0.id == left }, "\(left)")
        }
        #expect(names.allSatisfy { !$0.title.isEmpty && !$0.symbol.isEmpty })
    }
}

/// Answers the list of own metrics; `nil` is offline. Held, it answers on
/// ``release()``.
private actor ListAPI: APIClientProtocol {
    private var list: [CustomMetricDTO]?
    private var isHeld: Bool
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var reads = 0

    init(list: [CustomMetricDTO]?, isHeld: Bool = false) {
        self.list = list
        self.isHeld = isHeld
    }

    func answer(with list: [CustomMetricDTO]) {
        self.list = list
    }

    func untilAsked() async {
        while reads == 0 {
            await Task.yield()
        }
    }

    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held = []
    }

    func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
        reads += 1
        if isHeld { await withCheckedContinuation { held.append($0) } }
        guard let list else { throw HLError.offline }
        let data = try JSONEncoder.hlDefault.encode(ListCustomMetricsResponse(customMetrics: list))
        return try JSONDecoder.hlDefault.decode(T.self, from: data)
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.offline
    }
}
