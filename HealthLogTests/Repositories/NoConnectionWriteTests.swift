import Foundation
@testable import HealthLog
import Network
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// A write made without a connection was never sent. These tests meet real
/// sockets on this machine instead of thrown errors: the app's session waits
/// for connectivity, so a closed port ends in the same `timedOut` as a server
/// that took the request and never answered, and a thrown `notConnected` never
/// showed that.
@Suite("A write without a connection", .serialized, .isolatedSkipRegister, .mockURLSession)
struct NoConnectionWriteTests {
    private static let timing = APITransportTiming(request: 1.5, resource: 3, writeGrace: .milliseconds(200))

    private func client(port: UInt16, timing: APITransportTiming = Self.timing) throws -> APIClient {
        let keychain = InMemoryKeychain()
        try keychain.setString("bearer-wa", forKey: KeychainKey.authToken)
        try keychain.setString(WAFixture.owner, forKey: KeychainKey.userID)
        return APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "http://127.0.0.1:\(port)")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.4",
                buildNumber: "1"
            ),
            keychain: keychain,
            sessionConfiguration: .ephemeral,
            retryClock: APIRetryClock(now: { Date() }, sleep: { _ in }),
            timing: timing
        )
    }

    private func write(maxRetries: Int = 3) throws -> APIRequest<EmptyResponse> {
        try .post(
            "/api/allergies",
            body: ["substance": "Penicillin"],
            encoder: .hlDefault,
            idempotencyKey: IdempotencyKey(),
            maxRetries: maxRetries
        )
    }

    private func failure(_ api: APIClient, _ request: APIRequest<EmptyResponse>) async -> HLError? {
        do {
            _ = try await api.send(request)
            return nil
        } catch {
            return error as? HLError
        }
    }

    @Test("a closed port is no connection, said once and quickly")
    func closedPort() async throws {
        let port = try await LocalPort.closed()
        let started = ContinuousClock.now
        #expect(try await failure(client(port: port), write()) == .offline)
        #expect(ContinuousClock.now - started < .seconds(2.5), "one wait, not four")
    }

    @Test("a server that takes the request and stays silent may have it")
    func silentPort() async throws {
        let server = try await LocalPort.listen(.silent)
        defer { server.stop() }
        #expect(try await failure(client(port: server.port), write(maxRetries: 0)) == .network(.timeout))
        #expect(server.requests == 1)
    }

    @Test("sent once, then no connection: the write may still have landed")
    func sentThenGone() async throws {
        let server = try await LocalPort.listen(.answerThenClose(status: 503))
        defer { server.stop() }
        #expect(try await failure(client(port: server.port), write()) == .network(.timeout))
        #expect(server.requests == 1)
    }

    @Test("a weekend away from the home server: the entry goes out once when it is back")
    func weekendOffline() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let api = try await client(port: LocalPort.closed())
        await #expect(throws: HLError.offline) {
            _ = try await AllergiesRepository(api: api, outbox: outbox)
                .create(AllergyCreate(substance: "Penicillin", category: .medication))
        }
        let row = try #require(await outbox.snapshot.first)
        #expect(OutboxReplayService.unconfirmedSince(row.lastError) == nil, "nothing left the phone, so nothing is unconfirmed")

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 201, WAFixture.allergyCreated)
        }
        let clock = C4Clock()
        clock.advance(by: 48 * 3600)
        await WAFixture.replay(outbox: outbox, clock: clock).runOnce()
        #expect(wire.all == [WAWireCall(method: "POST", path: "/api/allergies", key: row.idempotencyKey)])
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    /// The update path: 1.7.3 set such a row aside and offered no way back.
    @Test("an entry an earlier build set aside is listed and goes out with Send again")
    func setAsideByEarlierBuild() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        await #expect(throws: HLError.network(.timeout)) {
            _ = try await AllergiesRepository(api: WAFailingAPI(error: .network(.timeout)), outbox: outbox)
                .create(AllergyCreate(substance: "Penicillin", category: .medication))
        }
        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 201, WAFixture.allergyCreated)
        }
        let clock = C4Clock()
        clock.advance(by: 48 * 3600)
        let replay = WAFixture.replay(outbox: outbox, clock: clock)
        await replay.runOnce()
        #expect(wire.all.isEmpty)
        #expect(await outbox.heldGroups() == [OutboxHeldGroup(reason: .unconfirmedTooLong, count: 1)])

        #expect(try await outbox.rearmHeld() == 1)
        await replay.runOnce()
        #expect(wire.all.count == 1)
        #expect(await outbox.heldGroups().isEmpty)
        #expect(await outbox.snapshot.isEmpty)
    }

    /// The server knows a reading by its instant but brings a deleted one back
    /// when it is sent again. One that may have arrived therefore waits for the
    /// person, and "Send again" asks once.
    @Test("a reading that may have arrived days ago goes out with Send again, and once")
    func readingWaitedForDays() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let clock = C4Clock()
        let (create, _) = try Self.entryAndChange(.createMeasurement, at: clock.now, marker: Self.marker(clock))
        try await outbox.enqueue(create)

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            let body = #"{"data":null,"error":"exists","meta":{"errorCode":"measurement.duplicate_timestamp"}}"#
            return WAFixture.reply(req, 409, Data(body.utf8))
        }
        clock.advance(by: 48 * 3600)
        let replay = WAFixture.replay(outbox: outbox, clock: clock)
        await replay.runOnce()
        #expect(wire.all.isEmpty)
        #expect(await outbox.heldGroups() == [OutboxHeldGroup(reason: .unconfirmedTooLong, count: 1)])

        #expect(try await outbox.rearmHeld() == 1)
        await replay.runOnce()
        #expect(wire.all.map(\.path) == ["/api/measurements"])
        await replay.runOnce()
        #expect(wire.all.count == 1, "one the server already has is not asked about again")
        #expect(await outbox.snapshot.isEmpty)
    }

    /// 1.7.3 left no trace of a delete made on such an entry, so nobody but the
    /// person can say whether it is still wanted.
    @Test("what 1.7.3 set aside stays set aside, and stays on the device", arguments: [false, true])
    func setAsideStays(corrected: Bool) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let clock = C4Clock()
        let marker = Self.marker(clock)
        let (create, edit) = try Self.entryAndChange(.createMeasurement, at: clock.now, marker: marker)
        try await outbox.enqueue(create)
        try await outbox.markDeadLetter(id: create.id, lastError: marker, now: clock.now)
        if corrected {
            try await outbox.enqueue(edit)
            try await outbox.markDeadLetter(id: edit.id, lastError: "404", now: clock.now)
        }

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Self.stored(.createMeasurement))
        }
        clock.advance(by: 48 * 3600)
        let replay = WAFixture.replay(outbox: outbox, clock: clock)
        await replay.runOnce()
        await replay.runOnce()
        #expect(wire.all.isEmpty)
        #expect(await outbox.deadLetterCount == (corrected ? 2 : 1))
    }

    /// Made without a connection they wait for days. `alreadyTried`: 1.7.3 noted
    /// the entry as maybe sent, sent the change past it to an id no server
    /// knows, and lost the answer.
    @Test(
        "an entry and its change that waited arrive in order",
        arguments: [OutboxQueue.Operation.Kind.updateMeasurement, .deleteMeasurement, .updateMood, .deleteMood], [false, true]
    )
    func changeFollowsItsEntry(change kind: OutboxQueue.Operation.Kind, alreadyTried: Bool) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let clock = C4Clock()
        let marker = alreadyTried ? Self.marker(clock) : nil
        let isMood = kind == .updateMood || kind == .deleteMood
        let isDelete = kind == .deleteMood || kind == .deleteMeasurement
        let entry: OutboxQueue.Operation.Kind = isMood ? .logMood : .createMeasurement
        let (create, change) = try Self.entryAndChange(entry, deleted: isDelete, at: clock.now, marker: marker)
        try await outbox.enqueue(create)
        try await outbox.enqueue(change)
        if alreadyTried { try await outbox.touchAttempt(id: change.id, lastError: marker) }
        clock.advance(by: alreadyTried ? 2 * 3600 : 48 * 3600)
        let replay = WAFixture.replay(outbox: outbox, clock: clock)

        let down = WAWireLog()
        MockURLProtocol.install { req in
            down.record(req)
            return WAFixture.reply(req, 503)
        }
        await replay.runOnce()
        #expect(!down.all.isEmpty)
        #expect(down.all.allSatisfy { $0.method == "POST" }, "the change waits while its entry does")
        #expect(await outbox.snapshot.map(\.idempotencyKey) == ["k-create", "k-change"])

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return req.httpMethod == "DELETE" ? WAFixture.reply(req, 204) : WAFixture.reply(req, 200, Self.stored(entry))
        }
        clock.advance(by: 3600)
        await replay.runOnce()
        let route = isMood ? "/api/mood-entries" : "/api/measurements"
        #expect(wire.all == [
            WAWireCall(method: "POST", path: route, key: "k-create"),
            // A delete names its row and carries no key.
            WAWireCall(method: isDelete ? "DELETE" : "PUT", path: "\(route)/srv-1", key: isDelete ? "" : "k-change")
        ])
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    /// A blood pressure is two rows on the server. The correction is queued before
    /// either exists. `later`: it only gets through after a restart.
    @Test("a blood pressure corrected offline arrives with both corrected values", arguments: [false, true])
    func correctedBloodPressure(later: Bool) async throws {
        let container = try OutboxStore.makeInMemory()
        let clock = C4Clock()
        let outbox = WAFixture.queue(on: container)
        let reading = HealthLog.Measurement(
            id: "local-1", kind: .bloodPressure, recordedAt: clock.now,
            value: .bloodPressure(systolic: 140, diastolic: 90), source: .manual
        )
        try await outbox.enqueue(.init(
            kind: .createMeasurement,
            payload: JSONEncoder.hlDefault.encode(reading),
            createdAt: clock.now,
            clientEntityId: "local-1",
            lastError: Self.marker(clock)
        ))
        let shown = try await MeasurementsRepository(api: WAFixture.api(), outbox: outbox).update(
            id: "local-1", patch: MeasurementPatch(value: 140, measuredAt: clock.now, diastolic: 80), kind: .bloodPressure
        )
        #expect(shown.value == .bloodPressure(systolic: 140, diastolic: 80))

        let corrected = ["PUT /api/measurements/srv-sys 140", "PUT /api/measurements/srv-dia 80"]
        let first = Self.bloodPressureServer(takesEdits: !later)
        clock.advance(by: 3600)
        await WAFixture.replay(outbox: outbox, clock: clock).runOnce()
        #expect(Array(first.all.prefix(2)) == ["POST /api/measurements 140", "POST /api/measurements 90"])
        if later {
            #expect(await outbox.snapshot.map(\.clientEntityId) == ["srv-sys"])
            let second = Self.bloodPressureServer(takesEdits: true)
            clock.advance(by: 3600)
            await WAFixture.replay(outbox: WAFixture.queue(on: container), clock: clock).runOnce()
            #expect(second.all == corrected)
        } else {
            #expect(Array(first.all.dropFirst(2)) == corrected)
        }
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    /// Answers the two rows of a blood pressure and logs "METHOD path value".
    private static func bloodPressureServer(takesEdits: Bool) -> WATextLog {
        let log = WATextLog()
        MockURLProtocol.install { req in
            let body = (try? JSONSerialization.jsonObject(with: req.waBody)) as? [String: Any]
            let value = (body?["value"] as? Double).map { Int($0) } ?? 0
            let path = req.url?.path ?? ""
            log.add("\(req.httpMethod ?? "") \(path) \(value)")
            if req.httpMethod == "PUT", !takesEdits { return WAFixture.reply(req, 503) }
            let isDiastolic = path.hasSuffix("srv-dia") || body?["type"] as? String == "BLOOD_PRESSURE_DIA"
            let row = isDiastolic ? #""id":"srv-dia","type":"BLOOD_PRESSURE_DIA""# : #""id":"srv-sys","type":"BLOOD_PRESSURE_SYS""#
            return WAFixture.reply(req, 200, Data(#"{"data":{\#(row),"value":\#(value),"measuredAt":"2026-12-22T08:00:00Z"}}"#.utf8))
        }
        return log
    }

    private static func marker(_ clock: C4Clock) -> String {
        "\(OutboxReplayService.unconfirmedPrefix)\(Int(clock.now.timeIntervalSince1970))"
    }

    @Test("a correction does not overtake a create that sits out its back-off")
    func correctionWaitsForItsCreate() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let clock = C4Clock()
        let marker = Self.marker(clock)
        let (create, edit) = try Self.entryAndChange(.createMeasurement, at: clock.now, marker: marker)
        try await outbox.enqueue(create)
        try await outbox.touchAttempt(id: create.id, lastError: marker)
        try await outbox.enqueue(edit)

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Self.stored(.createMeasurement))
        }
        let replay = WAFixture.replay(outbox: outbox, clock: clock, attemptBackoff: 600)
        await replay.runOnce()
        #expect(wire.all.isEmpty)
        #expect(await outbox.snapshot.map(\.idempotencyKey) == ["k-create", "k-change"])

        clock.advance(by: 1200)
        await replay.runOnce()
        #expect(wire.all.map(\.path) == ["/api/measurements", "/api/measurements/srv-1"])
        #expect(await outbox.snapshot.isEmpty)
    }

    private static func entryAndChange(
        _ kind: OutboxQueue.Operation.Kind,
        deleted: Bool = false,
        at start: Date,
        marker: String?
    ) throws -> (create: OutboxQueue.Operation, change: OutboxQueue.Operation) {
        let encoder = JSONEncoder.hlDefault
        let entry: Data
        let change: Data
        if kind == .logMood {
            entry = try encoder.encode(MoodEntry(id: "local-1", recordedAt: start, score: 2))
            change = try deleted
                ? encoder.encode(OutboxQueue.Payloads.DeleteMood(id: "local-1"))
                : encoder.encode(OutboxQueue.Payloads.UpdateMood(id: "local-1", patch: MoodEntryPatch(score: 4)))
        } else {
            entry = try encoder.encode(
                HealthLog.Measurement(id: "local-1", kind: .weight, recordedAt: start, value: .scalar(82.5), source: .manual)
            )
            change = try deleted
                ? encoder.encode(OutboxQueue.Payloads.DeleteMeasurement(id: "local-1"))
                : encoder.encode(OutboxQueue.Payloads.UpdateMeasurement(
                    id: "local-1", patch: MeasurementPatch(value: 72.5), kind: .weight
                ))
        }
        return (
            OutboxQueue.Operation(
                kind: kind,
                payload: entry,
                idempotencyKey: "k-create",
                createdAt: start,
                clientEntityId: "local-1",
                lastError: marker
            ),
            OutboxQueue.Operation(
                kind: kind == .logMood ? (deleted ? .deleteMood : .updateMood) : (deleted ? .deleteMeasurement : .updateMeasurement),
                payload: change,
                idempotencyKey: "k-change",
                createdAt: start.addingTimeInterval(60),
                clientEntityId: "local-1"
            )
        )
    }

    private static func stored(_ kind: OutboxQueue.Operation.Kind) -> Data {
        let body = kind == .logMood
            ? #"{"data":{"id":"srv-1","mood":"GUT","tags":[],"moodLoggedAt":"2026-12-22T08:00:00Z","source":"MANUAL"}}"#
            : #"{"data":{"id":"srv-1","type":"WEIGHT","value":72.5,"measuredAt":"2026-12-22T08:00:00Z"}}"#
        return Data(body.utf8)
    }
}

private final class WATextLog: Sendable {
    private let lines = Mutex<[String]>([])

    var all: [String] {
        lines.withLock { $0 }
    }

    func add(_ line: String) {
        lines.withLock { $0.append(line) }
    }
}

/// A port on this machine that is closed, silent, or answers once.
private final class LocalPort: Sendable {
    enum Behaviour {
        case silent
        case answerThenClose(status: Int)
    }

    let port: UInt16
    private let listener: NWListener
    private let count: Mutex<Int>

    var requests: Int {
        count.withLock { $0 }
    }

    private init(port: UInt16, listener: NWListener, behaviour _: Behaviour) {
        self.port = port
        self.listener = listener
        count = Mutex(0)
    }

    func stop() {
        listener.cancel()
    }

    /// A port nobody listens on any more.
    static func closed() async throws -> UInt16 {
        let server = try await listen(.silent)
        server.stop()
        try await Task.sleep(for: .milliseconds(50))
        return server.port
    }

    static func listen(_ behaviour: Behaviour) async throws -> LocalPort {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let box = Mutex<LocalPort?>(nil)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                guard data?.isEmpty == false else { return }
                box.withLock { $0 }?.count.withLock { $0 += 1 }
                guard case let .answerThenClose(status) = behaviour else { return }
                listener.cancel()
                let head = "HTTP/1.1 \(status) Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { state in
                guard case .ready = state, let port = listener.port?.rawValue else { return }
                if resumed.withLock({ let was = $0
                    $0 = true
                    return !was }) { continuation.resume(returning: port) }
            }
            listener.start(queue: .global())
        }
        let server = LocalPort(port: port, listener: listener, behaviour: behaviour)
        box.withLock { $0 = server }
        return server
    }
}

// swiftlint:enable force_unwrapping
