import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Synchronization
import Testing

/// **Two changes of one record reach the server in the order they were made.**
///
/// 5 mg waited in the queue while the server restarted, 10 mg went out
/// directly and landed, and the next pass sent the 5 mg after it.
@Suite("Outbox: changes of one record keep their order")
struct OutboxWriteOrderTests {
    /// A server that answers the medication and measurement routes and
    /// remembers every body it took. While `isDown` it answers 502, or fails
    /// with the error it is given.
    private final class Server: APIClientProtocol, Sendable {
        struct Call: Sendable, Equatable {
            let method: String
            let path: String
            let dose: String?
            let active: Bool?
        }

        let calls = Mutex<[Call]>([])
        let down = Mutex<HLError?>(nil)

        func isDown(_ value: Bool, with error: HLError = .server(status: 502, code: nil, message: "restarting")) {
            down.withLock { $0 = value ? error : nil }
        }

        var landed: [Call] {
            calls.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if let error = down.withLock({ $0 }) { throw error }
            let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let call = Call(
                method: request.method.rawValue, path: request.path, dose: body?["dose"] as? String, active: body?["active"] as? Bool
            )
            calls.withLock { $0.append(call) }
            let id = request.path.split(separator: "/").last.map(String.init) ?? "m"
            let row = #"{"id":"\#(id)","name":"M","dose":"\#(call.dose ?? "5 mg")","active":\#(call.active ?? true)}"#
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(row.utf8))
        }

        func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
            _ = try await send(request)
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("unused")
        }
    }

    private struct World {
        let server = Server()
        let outbox: OutboxQueue
        let medications: MedicationsRepository
        let replay: OutboxReplayService
        let replayRequests = Counter()

        init(backoff: TimeInterval = 60) throws {
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
            medications = MedicationsRepository(api: server, outbox: outbox)
            replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: medications,
                currentUserProvider: { "user-1" },
                attemptBackoff: backoff
            )
            outbox.setReplayTrigger { [replayRequests] in replayRequests.count.withLock { $0 += 1 } }
        }

        /// The outcome a store reports for a dose change.
        func setDose(_ dose: String, of id: String = "med-1") async -> String {
            do {
                _ = try await medications.update(id: id, patch: .init(dose: dose))
                return "saved"
            } catch let error as HLError where error.shouldPersistToOutbox {
                return "queued"
            } catch {
                return "failed"
            }
        }
    }

    private final class Counter: Sendable {
        let count = Mutex(0)
    }

    // MARK: - The finding

    @Test("an older waiting change never lands after a newer one")
    func newerChangeWins() async throws {
        let world = try World()
        world.server.isDown(true)
        #expect(await world.setDose("5 mg") == "queued")
        world.server.isDown(false)
        #expect(await world.setDose("10 mg") == "queued", "lines up behind the 5 mg")
        #expect(world.replayRequests.count.withLock { $0 } == 1, "and starts a pass")
        #expect(world.server.landed.isEmpty)

        await world.replay.runOnce()
        #expect(world.server.landed.map(\.dose) == ["5 mg", "10 mg"])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("another record is not held up, and a change with nothing before it goes out at once")
    func otherRecordsGoAhead() async throws {
        let world = try World()
        world.server.isDown(true)
        #expect(await world.setDose("5 mg", of: "med-1") == "queued")
        world.server.isDown(false)
        #expect(await world.setDose("7 mg", of: "med-2") == "saved")
        #expect(world.server.landed.map(\.path) == ["/api/medications/med-2"])
    }

    @Test("a row in its back-off holds the newer row of its record, not the others")
    func backOffHoldsTheRecord() async throws {
        let world = try World()
        world.server.isDown(true)
        _ = await world.setDose("5 mg", of: "med-1")
        await world.replay.runOnce() // fails, the 5 mg now waits its 60 s
        world.server.isDown(false)
        _ = await world.setDose("10 mg", of: "med-1")
        await world.replay.runOnce()
        #expect(world.server.landed.isEmpty, "the 10 mg must not overtake the 5 mg")
        #expect(await world.outbox.snapshot.count == 2)
    }

    @Test("two changes at once: the second leaves after the first has landed")
    func concurrentChanges() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
        let order = Mutex<[String]>([])
        let op = { (dose: String) in
            try OutboxQueue.Operation(
                kind: .updateMedication,
                payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.UpdateMedication(id: "m", patch: .init(dose: dose)))
            )
        }
        let first = try op("5 mg"), second = try op("10 mg")
        let (started, startedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        let earlier = Task {
            try await outbox.writeAhead(first) {
                startedContinuation.yield()
                for await _ in gate {
                    break
                }
                order.withLock { $0.append("5 mg") }
            }
        }
        for await _ in started {
            break
        }
        let later = Task { try await outbox.writeAhead(second) { order.withLock { $0.append("10 mg") } } }
        for _ in 0 ..< 500 {
            if await outbox.snapshot.count == 2 { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        gateContinuation.yield()
        try await earlier.value
        try await later.value
        #expect(order.withLock { $0 } == ["5 mg", "10 mg"])
        #expect(await outbox.snapshot.isEmpty)
    }

    // MARK: - Given-up rows

    @Test("a change that ran out of attempts holds nobody up, and goes once a newer one landed")
    func exhaustedRow() async throws {
        let world = try World(backoff: 0)
        world.server.isDown(true)
        _ = await world.setDose("5 mg")
        for _ in 0 ..< OutboxReplayService.defaultMaxAttempts {
            await world.replay.runOnce()
        }
        let row = try #require(await world.outbox.snapshot.first)
        try #require(row.holdReason(maxAttempts: OutboxReplayService.defaultMaxAttempts) == .retryBudgetExhausted)
        world.server.isDown(false)
        #expect(await world.setDose("10 mg") == "saved")
        #expect(await world.outbox.snapshot.isEmpty, "\"send again\" must not bring the 5 mg back")
    }

    @Test("a set-aside change of another field stays, one of the same field goes")
    func deadLetters() async throws {
        let world = try World()
        for patch in [MedicationsRepository.MedicationPatch(name: "N"), .init(dose: "5 mg")] {
            let op = try OutboxQueue.Operation(
                kind: .updateMedication,
                payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.UpdateMedication(id: "med-1", patch: patch))
            )
            try await world.outbox.enqueue(op)
            try await world.outbox.markDeadLetter(id: op.id)
        }
        #expect(await world.setDose("10 mg") == "saved")
        let left = await world.outbox.deadLetteredOperations
        #expect(left.count == 1)
        let payload = try JSONDecoder.hlDefault.decode(OutboxQueue.Payloads.UpdateMedication.self, from: #require(left.first).payload)
        #expect(payload.patch.name == "N")
    }

    // MARK: - Archive

    @Test("archiving switches the medication off and never deletes it")
    func archiveKeepsHistory() async throws {
        let world = try World()
        try await world.medications.archive(id: "med-1")
        #expect(world.server.landed == [.init(method: "PUT", path: "/api/medications/med-1", dose: nil, active: false)])
    }

    @Test("update path: an archiving a 1.7.3 build queued as DELETE is sent as a switch-off")
    func queuedDeleteArchives() async throws {
        let world = try World()
        try await world.outbox.enqueue(.init(
            kind: .deleteMedication,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.DeleteMedication(id: "med-1"))
        ))
        await world.replay.runOnce()
        #expect(world.server.landed == [.init(method: "PUT", path: "/api/medications/med-1", dose: nil, active: false)])
    }

    @Test("update path: a queued DELETE and a new change of the same medication keep their order")
    func queuedDeleteThenChange() async throws {
        let world = try World()
        try await world.outbox.enqueue(.init(
            kind: .deleteMedication,
            payload: JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.DeleteMedication(id: "med-1"))
        ))
        await #expect(throws: HLError.self) { _ = try await world.medications.update(id: "med-1", patch: .init(active: true)) }
        await world.replay.runOnce()
        #expect(world.server.landed.map(\.active) == [false, true])
    }

    @Test("undo while the archiving waits: nothing is sent at all")
    func undoWithdraws() async throws {
        let world = try World()
        world.server.isDown(true, with: .offline)
        await #expect(throws: HLError.self) { try await world.medications.archive(id: "med-1") }
        #expect(await world.medications.withdrawQueuedArchive(id: "med-1"))
        world.server.isDown(false)
        await world.replay.runOnce()
        #expect(world.server.landed.isEmpty)
        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"), "nothing left to take back")
    }

    @Test("a waiting change of the dose is no archiving")
    func onlyArchivingIsWithdrawn() async throws {
        let world = try World()
        world.server.isDown(true)
        _ = await world.setDose("5 mg")
        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"))
        #expect(await world.outbox.snapshot.count == 1)
    }

    // MARK: - Every kind

    /// One payload per kind that changes a record.
    private static func samples() throws -> [OutboxQueue.Operation.Kind: Data] {
        let ids = #"{"id":"x","patch":{},"kind":"weight","medicationId":"m","eventId":"x","logId":"x","itemId":"x","rowId":"x","writeKey":"k","#
            + #""keyIsOnRow":false,"skipped":false,"isAnswered":false,"ids":["x"],"#
            + #""visitId":"v","questionId":"x","done":true,"#
            + #""metricID":"c","entryID":"x","episodeId":"e","body":{"date":"2026-12-24","symptoms":[],"loggedAt":"2026-12-24T08:00:00Z"},"#
            + #""layout":{},"request":{"action":"start","date":"2026-12-24","loggedAt":"2026-12-24T08:00:00Z"}}"#
        return Dictionary(uniqueKeysWithValues: OutboxQueue.Operation.Kind.allCases.map { ($0, Data(ids.utf8)) })
    }

    @Test("every kind that changes a record names it", arguments: OutboxQueue.Operation.Kind.allCases)
    func everyKindNamesItsRecord(_ kind: OutboxQueue.Operation.Kind) throws {
        let payload = try #require(Self.samples()[kind])
        let targets = OutboxQueue.Operation(kind: kind, payload: payload).targets
        #expect(targets.isEmpty != kind.changesRecord, "\(kind.rawValue): \(targets)")
    }
}
