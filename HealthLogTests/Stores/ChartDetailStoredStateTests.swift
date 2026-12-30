import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **A metric page shows its last known state, with its age, until the server
/// answers (#204).**
@Suite("Chart detail: the stored state first (#204)", .serialized, .mockURLSession)
@MainActor
struct ChartDetailStoredStateTests {
    private struct Reach: ReachabilityProviding {
        let online: Bool

        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.finish() } }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    /// Holds every measurement request until the test has looked.
    private final class Wire: @unchecked Sendable {
        private let condition = NSCondition()
        private var isOpen = false

        func open() {
            condition.lock()
            isOpen = true
            condition.broadcast()
            condition.unlock()
        }

        func pass() {
            let deadline = Date().addingTimeInterval(30)
            condition.lock()
            while !isOpen, condition.wait(until: deadline) {}
            condition.unlock()
        }
    }

    private struct Rig {
        let store: ChartDetailStore
        let cache: SWRCache
        let wire: Wire
    }

    private func makeRig(kind: MetricKind = .weight, status: Int = 200, online: Bool = true) throws -> Rig {
        let wire = Wire()
        let now = Date.now
        func iso(_ hoursAgo: Double) -> String {
            now.addingTimeInterval(-hoursAgo * 3600).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        let series = #"{"data":{"kind":"weight","points":[{"id":"n1","at":"\#(iso(48))","value":90},{"id":"n2","at":"\#(iso(1))","value":91}],"#
            + #""stats":{"mean":90.5,"min":90,"max":91,"stdDev":0.5,"count":2}}}"#
        let page = #"{"data":{"measurements":[{"id":"n2","type":"WEIGHT","value":91,"measuredAt":"\#(iso(1))","source":"MANUAL"}]}}"#
        MockURLProtocol.install { request in
            let path = request.url!.path
            func answer(_ code: Int, _ body: String) -> (HTTPURLResponse, Data?) {
                (HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            guard path.hasPrefix("/api/measurements") else { return answer(404, "{}") }
            wire.pass()
            guard status == 200 else { return answer(status, #"{"data":null,"error":"boom"}"#) }
            return answer(200, path.hasSuffix("/series") ? series : page)
        }
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local"),
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: environment, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: Reach(online: online))
        let store = try ChartDetailStore(
            kind: kind,
            measurementsRepo: MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr),
            insightsRepo: MetricInsightsRepository(api: api),
            heightCmProvider: { 180 }
        )
        return Rig(store: store, cache: cache, wire: wire)
    }

    /// A stored month of weight, written `age` ago: 80 kg yesterday.
    private func seed(_ cache: SWRCache, age: TimeInterval, page: Bool = true) async throws -> Date {
        let writtenAt = Date.now.addingTimeInterval(-age)
        let points = [3.0, 1.0].map { days in
            SeriesPoint(id: "s\(days)", at: writtenAt.addingTimeInterval(-days * 86400), value: 80, secondary: nil)
        }
        let series = MeasurementSeries(
            kind: .weight,
            points: points,
            stats: SeriesStats(mean: 80, min: 80, max: 80, stdDev: 0, count: 2)
        )
        try await cache.write(
            .measurementSeries(kind: .weight, days: 30),
            payload: JSONEncoder.hlDefault.encode(series),
            at: writtenAt
        )
        if page {
            let reading = HealthLog.Measurement(id: "s1.0", kind: .weight, recordedAt: points[1].at, value: .scalar(80))
            try await cache.write(
                .measurementsRecentKind(type: "WEIGHT", limit: 400),
                payload: JSONEncoder.hlDefault.encode([reading]),
                at: writtenAt
            )
        }
        return writtenAt
    }

    private func settle(_ condition: () -> Bool) async -> Bool {
        for _ in 0 ..< 2000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test("the stored curve and reading stand with their age while the server is asked, then give way")
    func storedThenFresh() async throws {
        let rig = try makeRig()
        defer { rig.wire.open() }
        let writtenAt = try await seed(rig.cache, age: 3600)
        let load = Task { await rig.store.load() }

        #expect(await settle { rig.store.storedStateFrom != nil }, "nothing was drawn while the server was asked")
        #expect(rig.store.isLoading, "the card stays dimmed until the answer lands")
        #expect(rig.store.chartPoints.map(\.value) == [80, 80])
        #expect(rig.store.latestPoint?.value == 80, "the reading, not a bucket of the series")
        #expect(rig.store.dataState.hasValue)
        let shown = try #require(rig.store.storedStateFrom)
        #expect(abs(shown.timeIntervalSince(writtenAt)) < 1)
        #expect(rig.store.pageAgeCaption() != nil, "an old state is never shown without its age")
        let oldLine = try #require(rig.store.pageAgeLine())
        #expect(oldLine == rig.store.pageAgeCaption())
        #expect(rig.store.rangeChange == nil, "a verdict has no age of its own and waits")

        rig.wire.open()
        await load.value
        #expect(rig.store.chartPoints.map(\.value) == [90, 91])
        #expect(rig.store.latestPoint?.value == 91)
        #expect(rig.store.storedStateFrom == nil)
        #expect(rig.store.pageAgeCaption() == nil)
        // The line keeps its place and says when the answer came.
        let gaveWay = try #require(rig.store.storedStateGaveWayAt)
        #expect(abs(gaveWay.timeIntervalSinceNow) < 60)
        #expect(rig.store.pageAgeLine() != nil)
        #expect(rig.store.pageAgeLine() != oldLine)
    }

    @Test("the server fails: the stored state stays, with its age and the error")
    func failureKeepsTheAge() async throws {
        let rig = try makeRig(status: 400)
        rig.wire.open()
        _ = try await seed(rig.cache, age: 3600)
        await rig.store.load()
        #expect(rig.store.error != nil)
        #expect(rig.store.chartPoints.map(\.value) == [80, 80])
        #expect(rig.store.pageAgeCaption() != nil)
    }

    @Test("too old, or only half there: the page waits for the server")
    func neitherOldNorHalf() async throws {
        for (age, page) in [(2.0 * 86400, true), (3600, false)] {
            let rig = try makeRig()
            _ = try await seed(rig.cache, age: age, page: page)
            let limit = 400
            await rig.store.showStoredStateIfEmpty(range: .month, limit: limit)
            #expect(rig.store.series == nil, "age \(age), page \(page)")
            #expect(rig.store.storedStateFrom == nil)
            rig.wire.open()
        }
        #expect(ChartDetailStore.storedStateLimit(rangeDays: 1) < 4 * 3600, "a day's window moves within hours")
        #expect(ChartDetailStore.storedStateLimit(rangeDays: 7) == 86400)
        #expect(ChartDetailStore.storedStateLimit(rangeDays: 3650) == 86400)
    }

    @Test("what already stands on the page is not replaced by an older state")
    func neverReplacesWhatStands() async throws {
        let rig = try makeRig()
        rig.wire.open()
        await rig.store.load()
        #expect(rig.store.latestPoint?.value == 91)
        #expect(rig.store.pageAgeLine() == nil, "current from the start, so there is no line")
        _ = try await seed(rig.cache, age: 3600)
        await rig.store.showStoredStateIfEmpty(range: .month, limit: 400)
        #expect(rig.store.latestPoint?.value == 91)
        #expect(rig.store.storedStateFrom == nil)
    }

    @Test("offline an old state is shown with its age, however old it is")
    func offlineShowsTheAge() async throws {
        for age: TimeInterval in [3600, 5 * 86400] {
            let rig = try makeRig(online: false)
            rig.wire.open()
            let writtenAt = try await seed(rig.cache, age: age)
            await rig.store.load()
            #expect(rig.store.error == nil)
            #expect(!rig.store.isLoading)
            #expect(rig.store.latestPoint?.value == 80, "age \(age)")
            let shown = rig.store.storedStateFrom ?? .distantFuture
            #expect(abs(shown.timeIntervalSince(writtenAt)) < 1, "age \(age): old values without their age")
            #expect(rig.store.pageAgeCaption() != nil)
            #expect(rig.store.chartAgeCaption() != nil, "the full screen and VoiceOver say it too")
            #expect(rig.store.rangeChange == nil)
        }
    }

    @Test("offline the BMI made from an old weight series carries that age")
    func offlineBMI() async throws {
        let rig = try makeRig(kind: .bmi, online: false)
        rig.wire.open()
        _ = try await seed(rig.cache, age: 3600)
        await rig.store.load()
        #expect(rig.store.chartPoints.count == 2)
        #expect(rig.store.pageAgeCaption() != nil)
    }

    @Test("a kind without a series keeps its stored state when the server fails")
    func failureOfAKindWithoutSeries() async throws {
        let rig = try makeRig(kind: .activeEnergy, status: 500)
        rig.wire.open()
        let writtenAt = Date.now.addingTimeInterval(-3600)
        let rows = [2.0, 1.0].map { days in
            HealthLog.Measurement(
                id: "e\(days)", kind: .activeEnergy, recordedAt: writtenAt.addingTimeInterval(-days * 86400), value: .scalar(400)
            )
        }
        try await rig.cache.write(
            .measurementsRecentKind(type: "ACTIVE_ENERGY_BURNED:day", limit: 400),
            payload: JSONEncoder.hlDefault.encode(rows),
            at: writtenAt
        )
        // The second load fails over the kept state as well.
        for round in 1 ... 2 {
            await rig.store.load()
            #expect(rig.store.error != nil, "round \(round)")
            #expect(rig.store.recentInRange.count == 2, "round \(round): the stored readings are gone")
            #expect(rig.store.latestPoint?.value == 400)
            #expect(rig.store.dataState.hasValue)
            #expect(rig.store.pageAgeCaption() != nil)
        }
    }

    @Test("a part of the day carries an age once its newer read failed, and only then")
    func partOfDayAge() throws {
        let rig = try makeRig(kind: .bloodPressure)
        rig.wire.open()
        let readAt = Date.now.addingTimeInterval(-7200)
        rig.store.partOfDayChart.part = .morning
        rig.store.partOfDayChart.readAt = readAt
        rig.store.partOfDayChart.phase = .loaded
        #expect(rig.store.pageAgeCaption() == nil)
        rig.store.partOfDayChart.phase = .failed
        #expect(rig.store.chartAgeCaption() != nil)
        #expect(rig.store.pageAgeCaption() != nil)

        // The figures of the page are stored, the chosen part was just read.
        rig.store.partOfDayChart.phase = .loaded
        rig.store.storedStateFrom = readAt
        #expect(rig.store.chartAgeCaption() == nil)
        #expect(rig.store.pageAgeCaption() != nil)
    }
}

// swiftlint:enable force_unwrapping
