// HealthLog#2174 — a slow server behind a reverse proxy: `504` from the proxy,
// then `409` while the first request under the key is still running. The
// uploader waits on the same key, resends a gateway timeout once and then
// halves the chunk, down to 50 entries.

import Foundation
import Synchronization
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

@Suite("MeasurementBatchUploader on a slow server (HealthLog#2174)")
struct MeasurementBatchUploaderSlowServerTests {
    private static func entries(_ count: Int, prefix: String = "e") -> [HealthKitBatchEntryDTO] {
        (0 ..< count).map { idx in
            .init(
                hkIdentifier: "HKQuantityTypeIdentifierStepCount",
                value: Double(idx), unit: "count",
                startDate: Date(timeIntervalSince1970: 1_715_673_600 + TimeInterval(idx)),
                endDate: Date(timeIntervalSince1970: 1_715_673_660 + TimeInterval(idx)),
                externalId: "\(prefix)-\(idx)"
            )
        }
    }

    private static let gatewayTimeout = HLError.server(status: 504, code: nil, message: "HTTP 504")

    private static func uploader(
        _ api: ScriptedBatchAPI,
        sleeps: SleepLog,
        clock: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
    ) -> MeasurementBatchUploader {
        MeasurementBatchUploader(
            api: api,
            throttle: BatchSyncThrottle(maxPerWindow: 10000, jitter: 0 ... 0, sleep: { sleeps.record($0) }),
            clock: clock,
            syncTrigger: SyncTriggerContext()
        )
    }

    // MARK: - 409 in flight

    @Test("409 in flight, then 200: same key, accepted, no failure step")
    func inFlightThenAccepted() async throws {
        let api = ScriptedBatchAPI([.fail(.idempotencyReplayInFlight)])
        let sleeps = SleepLog()
        let uploader = Self.uploader(api, sleeps: sleeps)

        let outcomes = try await uploader.upload(Self.entries(3))

        #expect(outcomes.count == 1)
        #expect(outcomes.first?.successfulExternalIds == ["e-0", "e-1", "e-2"])
        let calls = api.calls
        #expect(calls.count == 2)
        #expect(Set(calls.map(\.key)).count == 1, "the resend keeps the key")
        #expect(sleeps.values == [MeasurementBatchUploader.inFlightRetryWait])
        let snapshot = await uploader.backoffSnapshot()
        #expect(snapshot.failuresInWindow == 0)
        #expect(snapshot.blockedUntil == nil)
    }

    @Test("409 in flight three times: throws, busy instead of a failure step")
    func inFlightThreeTimesThrows() async {
        let api = ScriptedBatchAPI(Array(repeating: .fail(.idempotencyReplayInFlight), count: 3))
        let sleeps = SleepLog()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let uploader = Self.uploader(api, sleeps: sleeps, clock: { now })

        await #expect(throws: HLError.idempotencyReplayInFlight) {
            try await uploader.upload(Self.entries(3))
        }

        let calls = api.calls
        #expect(calls.count == MeasurementBatchUploader.inFlightMaxAttempts)
        #expect(Set(calls.map(\.key)).count == 1)
        #expect(sleeps.values.count == 2)
        let snapshot = await uploader.backoffSnapshot()
        #expect(snapshot.failuresInWindow == 0)
        #expect(snapshot.step == 0)
        #expect(snapshot.blockedUntil == now.addingTimeInterval(MeasurementBatchUploader.inFlightRetryWait))
    }

    // MARK: - The reason a pause names (#247)

    @Test("the reason of a failed upload", arguments: [
        (HLError.server(status: 504, code: nil, message: ""), HealthUploadPauseReason.timeout),
        (.server(status: 502, code: nil, message: ""), .timeout),
        (.network(.timeout), .timeout),
        (.rateLimited(retryAfter: 30), .busy),
        (.idempotencyReplayInFlight, .busy),
        (.server(status: 503, code: nil, message: ""), .busy),
        (.offline, .offline),
        (.network(.connectionLost), .offline),
        (.server(status: 422, code: "x", message: ""), .rejected),
        (.server(status: 500, code: nil, message: ""), nil),
        (.unauthorized, nil)
    ] as [(HLError, HealthUploadPauseReason?)])
    func pauseReasonMapping(error: HLError, reason: HealthUploadPauseReason?) {
        #expect(HealthUploadPauseReason(error) == reason)
    }

    @Test("the uploader keeps its last reason through the block it caused, until a chunk is accepted")
    func pauseReasonIsKept() async throws {
        let api = ScriptedBatchAPI([.fail(.rateLimited(retryAfter: 60))])
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let clock = TestClock(start)
        let uploader = Self.uploader(api, sleeps: SleepLog(), clock: { clock.now })
        #expect(await uploader.pauseReason(since: start) == nil)

        await #expect(throws: HLError.rateLimited(retryAfter: 60)) { try await uploader.upload(Self.entries(3)) }
        #expect(await uploader.pauseReason(since: start) == .busy)

        // A run started later meets the same block before the wire.
        clock.advance(by: 30)
        #expect(await uploader.pauseReason(since: clock.now) == nil, "nothing was held back since then")
        await #expect(throws: BatchBackoffError.self) { try await uploader.upload(Self.entries(3)) }
        #expect(await uploader.pauseReason(since: clock.now) == .busy)

        clock.advance(by: 60)
        _ = try await uploader.upload(Self.entries(3))
        #expect(await uploader.pauseReason(since: start) == nil)
    }

    // MARK: - Gateway timeout

    @Test("504 then 200: no split, the resend keeps the key")
    func gatewayOnceThenAccepted() async throws {
        let api = ScriptedBatchAPI([.fail(Self.gatewayTimeout)])
        let uploader = Self.uploader(api, sleeps: SleepLog())

        let outcomes = try await uploader.upload(Self.entries(500))

        #expect(outcomes.map(\.chunk.count) == [500])
        let calls = api.calls
        #expect(calls.map(\.count) == [500, 500])
        #expect(calls[0].key == calls[1].key)
        #expect(await uploader.currentChunkSize() == 500)
    }

    @Test("504 twice: halves under their own keys, both accepted in order, the size stays reduced")
    func gatewayTwiceHalves() async throws {
        let api = ScriptedBatchAPI([.fail(Self.gatewayTimeout), .fail(Self.gatewayTimeout)])
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let uploader = Self.uploader(api, sleeps: SleepLog(), clock: { clock.now })
        let page = Self.entries(500)

        let outcomes = try await uploader.upload(page)

        #expect(outcomes.map(\.chunk.count) == [250, 250])
        #expect(outcomes.flatMap(\.successfulExternalIds) == page.map(\.externalId))
        let calls = api.calls
        #expect(calls.map(\.count) == [500, 500, 250, 250])
        #expect(calls.map(\.firstExternalId) == ["e-0", "e-0", "e-0", "e-250"])
        #expect(calls[0].key == calls[1].key)
        #expect(Set([calls[1].key, calls[2].key, calls[3].key]).count == 3, "each half has its own key")

        // The next page goes out at the reduced size right away.
        _ = try await uploader.upload(Self.entries(500, prefix: "next"))
        #expect(api.calls.dropFirst(4).map(\.count) == [250, 250])

        // Once the reduced size has expired a full chunk goes out, and its
        // success clears the memory.
        clock.advance(by: MeasurementBatchUploader.reducedChunkSizeLifetime + 1)
        _ = try await uploader.upload(Self.entries(500, prefix: "later"))
        #expect(api.calls.last?.count == 500)
        #expect(await uploader.currentChunkSize() == 500)
    }

    @Test("halving stops at 50 entries; the floor chunk throws as a failure")
    func gatewayFloor() async {
        let api = ScriptedBatchAPI(Array(repeating: .fail(Self.gatewayTimeout), count: 20))
        let uploader = Self.uploader(api, sleeps: SleepLog())

        await #expect(throws: Self.gatewayTimeout) {
            try await uploader.upload(Self.entries(100))
        }

        let counts = api.calls.map(\.count)
        #expect(counts == [100, 100, 50, 50])
        #expect(counts.allSatisfy { $0 >= MeasurementBatchUploader.minEntriesPerBatch })
        #expect(await uploader.backoffSnapshot().failuresInWindow == 1)

        let small = ScriptedBatchAPI(Array(repeating: .fail(Self.gatewayTimeout), count: 20))
        let smallUploader = Self.uploader(small, sleeps: SleepLog())
        await #expect(throws: Self.gatewayTimeout) {
            try await smallUploader.upload(Self.entries(99))
        }
        #expect(small.calls.map(\.count) == [99, 99], "two halves below 50 are not sent")
    }

    @Test("413: the body is too large, so halves go out under their own keys, down to one entry")
    func tooLargeHalves() async throws {
        let tooLarge = HLError.server(status: 413, code: "measurement.batch.payload_too_large", message: "")
        let api = ScriptedBatchAPI([.fail(tooLarge), .fail(tooLarge)])
        let uploader = Self.uploader(api, sleeps: SleepLog())
        let page = Self.entries(4)

        let outcomes = try await uploader.upload(page)

        #expect(outcomes.flatMap(\.successfulExternalIds) == page.map(\.externalId))
        #expect(api.calls.map(\.count) == [4, 2, 1, 1, 2])
        #expect(Set(api.calls.map(\.key)).count == 5)
        #expect(!MeasurementBatchUploader.asksForLess(tooLarge, than: 1))
    }

    @Test("a half still passes the acceptance gate on its own")
    func halfWithShortAnswerIsRefused() async {
        let api = ScriptedBatchAPI([.fail(Self.gatewayTimeout), .fail(Self.gatewayTimeout), .accept, .short])
        let uploader = Self.uploader(api, sleeps: SleepLog())

        await #expect(throws: (any Error).self) {
            try await uploader.upload(Self.entries(200))
        }
        #expect(api.calls.map(\.count) == [200, 200, 100, 100])
    }

    // MARK: - Transport mapping

    @Test("a 409 on the batch route reads as in flight unless it is a replay")
    func conflictMapping() throws {
        func response(_ path: String, replay: String?) throws -> HTTPURLResponse {
            let url = try #require(URL(string: "https://example.invalid\(path)"))
            let headers = replay.map { ["X-Idempotent-Replay": $0] }
            return try #require(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: headers))
        }
        let batch = "/api/measurements/batch"
        #expect(try APIClient.isBatchConflictInFlight(response(batch, replay: nil), code: "http.conflict"))
        #expect(try APIClient.isBatchConflictInFlight(response(batch, replay: nil), code: nil))
        #expect(try APIClient.isBatchConflictInFlight(response(batch, replay: "false"), code: "http.conflict"))
        #expect(try !APIClient.isBatchConflictInFlight(response(batch, replay: "true"), code: "http.conflict"))
        #expect(try !APIClient.isBatchConflictInFlight(response(batch, replay: nil), code: "measurement.excluded"))
        #expect(try !APIClient.isBatchConflictInFlight(response("/api/measurements", replay: nil), code: "http.conflict"))
        #if !SWIFT_PACKAGE
            #expect(HealthSampleConsumption.isUnreachable(HLError.idempotencyReplayInFlight))
        #endif
    }
}

// MARK: - Test doubles

private final class TestClock: Sendable {
    private let storage: Mutex<Date>

    init(_ start: Date) {
        storage = Mutex(start)
    }

    var now: Date {
        storage.withLock { $0 }
    }

    func advance(by interval: TimeInterval) {
        storage.withLock { $0 = $0.addingTimeInterval(interval) }
    }
}

private final class SleepLog: Sendable {
    private let storage = Mutex<[TimeInterval]>([])

    func record(_ interval: TimeInterval) {
        storage.withLock { $0.append(interval) }
    }

    var values: [TimeInterval] {
        storage.withLock { $0 }
    }
}

/// Answers each POST from a script; once the script is spent, every POST is
/// accepted with one `inserted` per posted entry.
private final class ScriptedBatchAPI: APIClientProtocol, Sendable {
    enum Step: Sendable {
        case fail(HLError)
        case accept
        /// One entry result fewer than posted.
        case short
    }

    struct Call: Sendable {
        let key: String
        let count: Int
        let firstExternalId: String?
    }

    private struct State {
        var script: [Step]
        var calls: [Call] = []
    }

    private let state: Mutex<State>

    init(_ script: [Step]) {
        state = Mutex(State(script: script))
    }

    var calls: [Call] {
        state.withLock { $0.calls }
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        guard let body = request.body else { throw HLError.unknown("scripted: no body") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(HealthKitBatchPayload.self, from: body)
        let step: Step = state.withLock { state in
            state.calls.append(Call(
                key: request.idempotencyKey.headerValue,
                count: payload.entries.count,
                firstExternalId: payload.entries.first?.externalId
            ))
            return state.script.isEmpty ? .accept : state.script.removeFirst()
        }
        var answered = payload.entries.count
        switch step {
        case let .fail(error): throw error
        case .accept: break
        case .short: answered -= 1
        }
        let response = HealthKitBatchResponseDTO(
            processed: payload.entries.count,
            inserted: answered,
            duplicates: 0,
            skipped: [],
            entries: (0 ..< answered).map { .init(index: $0, status: .inserted) }
        )
        guard let typed = response as? T else { throw HLError.unknown("scripted: T mismatch") }
        return typed
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.unknown("scripted: download not implemented")
    }
}
