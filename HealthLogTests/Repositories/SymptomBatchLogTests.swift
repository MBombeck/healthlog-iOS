import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// #45 — several symptoms that came together, logged in one go as on the web:
/// one `POST /api/symptoms/events` each, one after the other, sharing time,
/// note and link. Offline the writes wait in the outbox (`createSymptomEvent`)
/// and go out under their own key once the server answers; a refusal part way
/// stops the run, so saving again writes only the rest.
///
/// Real `APIClient` + `MockURLProtocol`, as the other outbox suites.
@Suite("SYMPTOM — several at once, online and offline (#45)", .serialized, .mockURLSession)
struct SymptomBatchLogTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func makeReplay(api: APIClient, outbox: OutboxQueue) -> OutboxReplayService {
        OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            illnessRepo: IllnessRepository(api: api, outbox: outbox)
        )
    }

    private static let at = ISO8601DateFormatter.plain.date(from: "2026-11-30T07:30:00Z")!

    private static func picks() -> SymptomPicks {
        SymptomPicks(
            picked: ["def-headache", "def-nausea", "def-dizzy"],
            intensities: ["def-headache": 7, "def-nausea": 4, "def-dizzy": 2]
        )
    }

    private static func bodies() -> [SymptomEventCreate] {
        SymptomEventSheet.creates(picks(), occurredAt: at, note: "  nach dem Aufstehen ", episodeId: "ep-a")
    }

    private static func created(_ req: URLRequest, definition: String?) -> (HTTPURLResponse, Data) {
        let definition = definition ?? "?"
        let json = #"{"data":{"id":"ev-\#(definition)","definitionId":"\#(definition)","occurredAt":"2026-11-30T07:30:00Z","#
            + #""intensity":5,"note":null,"episodeId":"ep-a"},"error":null}"#
        return (HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
    }

    // MARK: - The bodies

    @Test("one create per pick, in the order picked, sharing time, note and link")
    func bodiesShareTimeNoteAndLink() {
        let bodies = Self.bodies()
        #expect(bodies.map(\.definitionId) == ["def-headache", "def-nausea", "def-dizzy"])
        #expect(bodies.map(\.intensity) == [7, 4, 2])
        #expect(Set(bodies.map(\.occurredAt)) == ["2026-11-30T07:30:00Z"])
        #expect(Set(bodies.compactMap(\.note)) == ["nach dem Aufstehen"])
        #expect(Set(bodies.compactMap(\.episodeId)) == ["ep-a"])
        // A pick still without an intensity is never sent.
        var open = Self.picks()
        open.toggle("def-cough", last: nil)
        #expect(SymptomEventSheet.creates(open, occurredAt: Self.at, note: "", episodeId: nil).count == 3)
    }

    // MARK: - Online

    @Test("online every pick is one POST and nothing stays in the outbox")
    func onlineWritesEach() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let recorder = RequestRecorder()
        MockURLProtocol.install { req in
            Self.created(req, definition: recorder.record(req))
        }
        let repo = SymptomEventsRepository(api: makeAPI(), outbox: outbox)
        let outcome = await repo.createAll(Self.bodies())
        #expect(outcome.failure == nil)
        #expect(outcome.saved == ["def-headache", "def-nausea", "def-dizzy"])
        #expect(outcome.queued == 0)
        #expect(recorder.lines == Array(repeating: "POST /api/symptoms/events", count: 3))
        #expect(recorder.definitions == ["def-headache", "def-nausea", "def-dizzy"])
        // Each write carries its own key.
        #expect(Set(recorder.keys).count == 3)
        #expect(await outbox.snapshot.isEmpty)
    }

    // MARK: - Offline

    @Test("offline every pick waits in the outbox and counts as saved")
    func offlineQueuesEach() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, nil)
        }
        let repo = SymptomEventsRepository(api: makeAPI(), outbox: outbox)
        let outcome = await repo.createAll(Self.bodies())
        #expect(outcome.failure == nil)
        #expect(outcome.saved.count == 3)
        #expect(outcome.queued == 3)
        let rows = await outbox.snapshot
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.kind == .createSymptomEvent })
        let stored = try rows.map {
            try JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.CreateSymptomEvent.self, from: $0.payload).body
        }
        #expect(Set(stored.map(\.definitionId)) == ["def-headache", "def-nausea", "def-dizzy"])
        #expect(Set(stored.map(\.occurredAt)) == ["2026-11-30T07:30:00Z"])
        #expect(Set(stored.compactMap(\.episodeId)) == ["ep-a"])
    }

    @Test("the queued symptoms go out at reachability under the key of their first send")
    func offlineThenReplay() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let api = makeAPI()
        let firstKeys = RequestRecorder()
        MockURLProtocol.install { req in
            firstKeys.record(req)
            return (HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, nil)
        }
        _ = await SymptomEventsRepository(api: api, outbox: outbox).createAll(Self.bodies())
        let queuedKeys = await Set(outbox.snapshot.map(\.idempotencyKey))
        #expect(queuedKeys.count == 3)

        let replayed = RequestRecorder()
        MockURLProtocol.install { req in
            Self.created(req, definition: replayed.record(req))
        }
        await makeReplay(api: api, outbox: outbox).runOnce()
        #expect(await outbox.snapshot.isEmpty)
        #expect(Set(replayed.definitions) == ["def-headache", "def-nausea", "def-dizzy"])
        #expect(Set(replayed.lines) == ["POST /api/symptoms/events"])
        // The replay reuses the persisted keys, so a write that had landed
        // is folded by the server instead of booked twice.
        #expect(Set(replayed.keys) == queuedKeys)
        #expect(queuedKeys.isSubset(of: Set(firstKeys.keys)))
    }

    @Test("a row stored before a restart replays as the plain POST under its key")
    func storedRowReplays() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let api = makeAPI()
        let body = SymptomEventCreate(definitionId: "def-cough", occurredAt: Self.at, intensity: 3, note: "", episodeId: nil)
        try await outbox.enqueue(.init(
            kind: .createSymptomEvent,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.CreateSymptomEvent(body: body)),
            idempotencyKey: "key-symptom-1"
        ))
        let recorder = RequestRecorder()
        MockURLProtocol.install { req in
            Self.created(req, definition: recorder.record(req))
        }
        await makeReplay(api: api, outbox: outbox).runOnce()
        #expect(await outbox.snapshot.isEmpty)
        #expect(recorder.keys == ["key-symptom-1"])
        #expect(recorder.definitions == ["def-cough"])
    }

    // MARK: - A refusal part way

    @Test("a refusal stops the run; only what landed counts and the rest is not sent")
    func refusalStopsTheRun() async throws {
        let outbox = try OutboxQueue(inMemory: true)
        let recorder = RequestRecorder()
        MockURLProtocol.install { req in
            let definition = recorder.record(req)
            if recorder.lines.count == 2 {
                return (
                    HTTPURLResponse(url: req.url!, statusCode: 422, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null,"error":"refused","meta":{"errorCode":"symptoms.episode.notOpen"}}"#.utf8)
                )
            }
            return Self.created(req, definition: definition)
        }
        let repo = SymptomEventsRepository(api: makeAPI(), outbox: outbox)
        let outcome = await repo.createAll(Self.bodies())
        #expect(outcome.saved == ["def-headache"])
        #expect(outcome.queued == 0)
        let failure = try #require(outcome.failure)
        #expect(SymptomEventsRepository.isEpisodeNotOpen(failure))
        #expect(recorder.definitions == ["def-headache", "def-nausea"])
        // A refused write is not kept for a retry.
        #expect(await outbox.snapshot.isEmpty)

        // The page keeps only the unsaved picks, so saving again writes the rest once.
        var picks = Self.picks()
        picks.keepOnly(picks.picked.filter { !outcome.saved.contains($0) })
        #expect(picks.picked == ["def-nausea", "def-dizzy"])
        let message = SymptomEventSheet.partialMessage(
            saved: outcome.saved.count,
            total: 3,
            reason: SymptomEventSheet.message(for: failure)
        )
        #expect(message?.hasPrefix(String(localized: "symptoms.save.partly \(1) \(3)")) == true)
        #expect(message?.hasSuffix(String(localized: "symptoms.error.episodeNotOpen")) == true)
        // Nothing saved: only the reason.
        #expect(SymptomEventSheet.partialMessage(saved: 0, total: 3, reason: "x") == "x")
    }

    @Test("without an outbox an offline write is a failure, never counted as saved")
    func noOutboxIsNotQueued() async {
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!, nil)
        }
        let outcome = await SymptomEventsRepository(api: makeAPI()).createAll(Self.bodies())
        #expect(outcome.saved.isEmpty)
        #expect(outcome.failure != nil)
    }
}

// MARK: - Recorder (file-private)

private final class RequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private struct Entry {
        let line: String
        let key: String?
        let definition: String?
    }

    private var entries: [Entry] = []

    /// Records the request and answers the symptom its body names (the
    /// body stream can be read only once).
    @discardableResult
    func record(_ req: URLRequest) -> String? {
        let body = (try? JSONSerialization.jsonObject(with: Self.bodyData(req) ?? Data())) as? [String: Any]
        let definition = body?["definitionId"] as? String
        lock.lock()
        defer { lock.unlock() }
        entries.append(Entry(
            line: "\(req.httpMethod ?? "") \(req.url?.path ?? "")",
            key: req.value(forHTTPHeaderField: "Idempotency-Key"),
            definition: definition
        ))
        return definition
    }

    /// `httpBody`, or the stream URLSession turns a POST body into.
    private static func bodyData(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    var lines: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.map(\.line)
    }

    var keys: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.compactMap(\.key)
    }

    var definitions: [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.compactMap(\.definition)
    }
}
