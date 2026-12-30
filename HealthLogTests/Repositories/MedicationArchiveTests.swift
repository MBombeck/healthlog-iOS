import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Synchronization
import Testing

/// **Archiving keeps the history.** Up to 1.7.3 it sent the DELETE that
/// removes the medication with every intake.
@Suite("Outbox: archiving a medication")
struct MedicationArchiveTests {
    /// A server that answers the medication and measurement routes and
    /// remembers every body it took. While `isDown` it answers 502.
    private final class Server: APIClientProtocol, Sendable {
        struct Call: Sendable, Equatable {
            let method: String
            let path: String
            let dose: String?
            let active: Bool?
        }

        let calls = Mutex<[Call]>([])
        let down = Mutex(false)

        func isDown(_ value: Bool) {
            down.withLock { $0 = value }
        }

        var landed: [Call] {
            calls.withLock { $0 }
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if down.withLock({ $0 }) { throw HLError.server(status: 502, code: nil, message: "restarting") }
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

        init() throws {
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
            medications = MedicationsRepository(api: server, outbox: outbox)
            replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: medications,
                currentUserProvider: { "user-1" }
            )
        }
    }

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

    @Test("undo while the archiving waits: nothing is sent at all")
    func undoWithdraws() async throws {
        let world = try World()
        world.server.isDown(true)
        await #expect(throws: HLError.self) { try await world.medications.archive(id: "med-1") }
        #expect(await world.medications.withdrawQueuedArchive(id: "med-1"))
        world.server.isDown(false)
        await world.replay.runOnce()
        #expect(world.server.landed.isEmpty)
        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"), "nothing left to take back")
    }

    @Test("restoring after an archiving that timed out: the old archiving never goes out again")
    func restoreAfterTimeout() async throws {
        let world = try World()
        world.server.isDown(true)
        await #expect(throws: HLError.self) { try await world.medications.archive(id: "med-1") }
        let row = try #require(await world.outbox.snapshot.first)
        let marker = "\(OutboxReplayService.unconfirmedPrefix)\(Int(Date.now.timeIntervalSince1970))"
        try await world.outbox.touchAttempt(id: row.id, lastError: marker)
        world.server.isDown(false)

        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"), "the server may have it, so the restore is still sent")
        #expect(await world.outbox.snapshot.isEmpty)
        _ = try await world.medications.update(id: "med-1", patch: .init(active: true))
        await world.replay.runOnce()
        #expect(world.server.landed.map(\.active) == [true])
    }

    @Test("a waiting change of the dose is no archiving")
    func onlyArchivingIsWithdrawn() async throws {
        let world = try World()
        world.server.isDown(true)
        await #expect(throws: HLError.self) { _ = try await world.medications.update(id: "med-1", patch: .init(dose: "5 mg")) }
        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"))
        #expect(await world.outbox.snapshot.count == 1)
    }
}
