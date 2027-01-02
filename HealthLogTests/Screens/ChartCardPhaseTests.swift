import Foundation
@testable import HealthLog
import Testing

/// **The detail chart says „Noch keine Daten" only when it is true.**
///
/// R2 1.4 item 8: `ChartCard` fell back to „Noch keine Daten" three seconds into
/// a load that had not finished, and after a failed one. ``ChartCardPhase`` is
/// the pure rule the card now renders from; the second suite drives the real
/// store through the two ways the old card lied.
@Suite("1.4 B1 · ChartCardPhase — Laden, Fehler und leer sind drei Zustände")
struct ChartCardPhaseTests {
    private static let sample = HealthLog.Measurement(
        id: "m1",
        kind: .weight,
        recordedAt: Date(timeIntervalSince1970: 1_800_000_000),
        value: .scalar(72)
    )

    @Test("Punkte entscheiden zuerst, auch während eines Ladevorgangs oder nach einem Fehler")
    func pointsDecideFirst() {
        #expect(ChartCardPhase.resolve(pointCount: 2, dataState: .loading, isLoading: true, hasError: true) == .chart)
        #expect(ChartCardPhase.resolve(pointCount: 1, dataState: .loading, isLoading: true, hasError: false) == .singlePoint)
    }

    @Test("Ein laufender Ladevorgang ist ein Spinner, auch wenn ein früherer leer endete")
    func inFlightLoadIsLoadingNotEmpty() {
        #expect(
            ChartCardPhase.resolve(pointCount: 0, dataState: .empty(reason: .noData), isLoading: true, hasError: false)
                == .loading
        )
        #expect(ChartCardPhase.resolve(pointCount: 0, dataState: .loading, isLoading: true, hasError: false) == .loading)
    }

    @Test("Noch nichts gefragt ist ein Spinner, kein Leerzustand")
    func nothingAskedYetIsLoading() {
        #expect(ChartCardPhase.resolve(pointCount: 0, dataState: .unknown, isLoading: false, hasError: false) == .loading)
    }

    @Test("Ein gescheiterter Ladevorgang zeigt den Fehler, nicht „Noch keine Daten“")
    func failedLoadIsFailed() {
        // The store collapses a failed load to `.empty(.noData)` so nothing spins
        // forever; the error is what tells the two apart.
        #expect(
            ChartCardPhase.resolve(pointCount: 0, dataState: .empty(reason: .noData), isLoading: false, hasError: true)
                == .failed
        )
    }

    @Test("Nur ein fertiger Ladevorgang ohne Punkte und ohne Fehler ist leer")
    func finishedEmptyLoadIsEmpty() {
        #expect(
            ChartCardPhase.resolve(pointCount: 0, dataState: .empty(reason: .noData), isLoading: false, hasError: false)
                == .empty
        )
        #expect(
            ChartCardPhase.resolve(
                pointCount: 0,
                dataState: .empty(reason: .outsideRange(latestAt: Self.sample.recordedAt)),
                isLoading: false,
                hasError: false
            ) == .empty
        )
        // A settled page with rows but no drawable series never spins forever.
        #expect(
            ChartCardPhase.resolve(
                pointCount: 0,
                dataState: .ready(latest: Self.sample, samples: [Self.sample]),
                isLoading: false,
                hasError: false
            ) == .empty
        )
    }
}

/// The store runs against ``ChartServerStub``, not against `APIClient` over a
/// mocked `URLSession`: the client's session gives up on a request after 60
/// seconds of wall-clock time and waits between retries, so on a stalled CI
/// machine an empty server turned into a timeout and the test went red. These
/// tests are about what the store makes of an answer, and the stub answers at
/// once, so no clock is involved.
@Suite("1.4 B1 · ChartDetailStore — langsames Netz und Fehler")
@MainActor
struct ChartCardLoadingHonestyTests {
    private func makeStore(
        kind: MetricKind,
        server: ChartServerStub,
        preLoadHook: (@Sendable () async -> Void)? = nil
    ) throws -> ChartDetailStore {
        try ChartDetailStore(
            kind: kind,
            measurementsRepo: MeasurementsRepository(api: server, outbox: OutboxQueue(inMemory: true)),
            insightsRepo: MetricInsightsRepository(api: server),
            resolveLocale: { "de" },
            preLoadHook: preLoadHook
        )
    }

    private func phase(_ store: ChartDetailStore) -> ChartCardPhase {
        ChartCardPhase.resolve(
            pointCount: store.chartPoints.count,
            dataState: store.dataState,
            isLoading: store.isLoading,
            hasError: store.error != nil
        )
    }

    @Test("Ein abgelöster Ladevorgang beendet den Spinner seines Nachfolgers nicht")
    func supersededLoadKeepsTheSpinner() async throws {
        let gate = HookGate()
        let store = try makeStore(kind: .weight, server: .empty, preLoadHook: { await gate.enter() })

        // Load 1 finishes its fan-out (empty) and parks in the pre-load hook.
        let first = Task { await store.load() }
        await gate.waitUntilEntered(1)
        #expect(store.isLoading)

        // Load 2 replaces it (a range change, a pull, a page re-entry) and parks
        // as well, standing for a request that is still on the wire.
        let second = Task { await store.load() }
        await gate.waitUntilEntered(2)

        // Load 1 unwinds only now, after load 2 has begun: the order a slow
        // network produces.
        await gate.release(1)
        await first.value

        #expect(store.isLoading, "the superseded load ended the spinner of the load still in flight")
        #expect(phase(store) == .loading, "a load in flight must not read „Noch keine Daten“")

        await gate.release(2)
        await second.value

        #expect(!store.isLoading)
        #expect(store.error == nil)
        #expect(phase(store) == .empty, "only the finished, empty load shows „Noch keine Daten“")
    }

    @Test("Eine Seite ohne Serie, die nicht lädt, ist ein Fehler und keine leere Historie")
    func failedPageWithoutSeriesIsAFailure() async throws {
        // `.bodyTemperature` has no `/series`, so the page is the only evidence.
        let store = try makeStore(kind: .bodyTemperature, server: .failing)
        await store.load()

        #expect(!store.isLoading)
        #expect(store.error != nil, "a failed read without a series must surface as an error")
        #expect(phase(store) == .failed)
    }

    @Test("Scheitern Serie und Seite, zeigt die Karte den Fehler")
    func failedSeriesIsAFailure() async throws {
        let store = try makeStore(kind: .weight, server: .failing)
        await store.load()

        #expect(store.error != nil)
        #expect(phase(store) == .failed)
    }

    @Test("Ein leerer Server bleibt „Noch keine Daten“")
    func emptyServerIsEmpty() async throws {
        let store = try makeStore(kind: .weight, server: .empty)
        await store.load()

        #expect(store.error == nil)
        #expect(phase(store) == .empty)
    }

    /// Parks each pre-load hook call until the test releases that call.
    private actor HookGate {
        private var entered = 0
        private var released: Set<Int> = []
        private var releaseWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
        private var entryWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

        func enter() async {
            entered += 1
            let call = entered
            let ready = entryWaiters.filter { $0.count <= entered }
            entryWaiters.removeAll { $0.count <= entered }
            ready.forEach { $0.continuation.resume() }
            guard !released.contains(call) else { return }
            await withCheckedContinuation { releaseWaiters[call] = $0 }
        }

        func waitUntilEntered(_ count: Int) async {
            guard entered < count else { return }
            await withCheckedContinuation { entryWaiters.append((count, $0)) }
        }

        func release(_ call: Int) {
            released.insert(call)
            releaseWaiters.removeValue(forKey: call)?.resume()
        }
    }
}

/// Answers every request at once, without a session, a timeout or a retry.
/// Bodies go through the app's own envelope and decoder.
private struct ChartServerStub: APIClientProtocol {
    /// Status and body for a request path.
    let answer: @Sendable (_ path: String) -> (status: Int, body: String)

    /// Every account read answers „no rows"; the insights reads 404.
    static let empty = ChartServerStub { path in
        if path.contains("/api/insights/") {
            return (404, "{}")
        }
        if path.contains("/api/measurements/series") {
            return (
                200,
                #"{"data":{"kind":"weight","points":[],"stats":{"mean":0,"min":0,"max":0,"stdDev":0,"count":0}}}"#
            )
        }
        return (200, #"{"data":{"measurements":[]}}"#)
    }

    /// Every read answers 500.
    static let failing = ChartServerStub { _ in (500, "{}") }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        let (status, body) = answer(request.path)
        guard status == 200 else {
            throw HLError.server(status: status, code: nil, message: "HTTP \(status)")
        }
        let envelope = try JSONDecoder.hlDefault.decode(APIEnvelope<T>.self, from: Data(body.utf8))
        guard let payload = envelope.data else {
            throw HLError.decoding("no data for \(request.path)")
        }
        return payload
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {
        throw HLError.unknown("not stubbed")
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.unknown("not stubbed")
    }
}
