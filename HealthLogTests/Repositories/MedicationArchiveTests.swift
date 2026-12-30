import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import SwiftData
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
        let down = Mutex<HLError?>(nil)
        /// The request arrives and is stored; only its answer is lost.
        let answerLost = Mutex<HLError?>(nil)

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
            if let lost = answerLost.withLock({ $0 }) { throw lost }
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
        let server: Server
        let outbox: OutboxQueue
        let medications: MedicationsRepository
        let replay: OutboxReplayService

        /// A second world over the same store and server is the app after a
        /// restart: the rows are there, nothing that lived in memory is.
        init(container: ModelContainer? = nil, server: Server = Server()) throws {
            self.server = server
            outbox = try OutboxQueue(testContainer: container ?? OutboxStore.makeInMemory(), currentOwnerProvider: { "user-1" })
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
        world.server.isDown(true, with: .offline)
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

    /// The app's first send, not a replay: nothing had noted the lost answer,
    /// and the undo then told the server nothing.
    @Test("undo right after an archiving whose answer was lost: the medication is switched on again", arguments: [
        HLError.network(.timeout), .network(.connectionLost), .server(status: 500, code: nil, message: ""),
        .server(status: 502, code: nil, message: ""), .server(status: 503, code: nil, message: ""), .server(
            status: 504,
            code: nil,
            message: ""
        )
    ])
    func undoAfterLostAnswer(lost: HLError) async throws {
        let world = try World()
        world.server.answerLost.withLock { $0 = lost }
        await #expect(throws: HLError.self) { try await world.medications.archive(id: "med-1") }
        #expect(world.server.landed.map(\.active) == [false], "the server has it")
        world.server.answerLost.withLock { $0 = nil }

        #expect(await !world.medications.withdrawQueuedArchive(id: "med-1"), "it may have landed, so the restore goes out")
        _ = try await world.medications.update(id: "med-1", patch: .init(active: true))
        await world.replay.runOnce()
        #expect(world.server.landed.map(\.active) == [false, true])
    }

    @Test("the same undo without a connection survives a restart and goes out after it")
    func undoOfflineThenRestart() async throws {
        let container = try OutboxStore.makeInMemory()
        let before = try World(container: container)
        before.server.answerLost.withLock { $0 = .network(.timeout) }
        await #expect(throws: HLError.self) { try await before.medications.archive(id: "med-1") }
        before.server.answerLost.withLock { $0 = nil }
        before.server.isDown(true)
        #expect(await !before.medications.withdrawQueuedArchive(id: "med-1"))
        await #expect(throws: HLError.self) { _ = try await before.medications.update(id: "med-1", patch: .init(active: true)) }

        let after = try World(container: container, server: before.server)
        after.server.isDown(false)
        await after.replay.runOnce()
        #expect(after.server.landed.map(\.active) == [false, true])
        #expect(await after.outbox.snapshot.isEmpty)
    }

    @Test("without a connection from the start nothing was sent, before and after a restart")
    func undoOfflineNeverSent() async throws {
        let container = try OutboxStore.makeInMemory()
        let before = try World(container: container)
        before.server.isDown(true, with: .offline)
        await #expect(throws: HLError.self) { try await before.medications.archive(id: "med-1") }
        let after = try World(container: container, server: before.server)
        #expect(await after.medications.withdrawQueuedArchive(id: "med-1"))
        after.server.isDown(false)
        await after.replay.runOnce()
        #expect(after.server.landed.isEmpty)
    }

    @Test("an archiving with a lost answer goes out again however old it is")
    func lostAnswerIsNotHeld() async throws {
        let container = try OutboxStore.makeInMemory()
        let world = try World(container: container)
        world.server.answerLost.withLock { $0 = .network(.timeout) }
        await #expect(throws: HLError.self) { try await world.medications.archive(id: "med-1") }
        world.server.answerLost.withLock { $0 = nil }
        let row = try #require(await world.outbox.snapshot.first)
        #expect(await !world.replay.holdsThisPass(row, now: .now.addingTimeInterval(3 * 24 * 3600)))
        await world.replay.runOnce()
        #expect(world.server.landed.map(\.active) == [false, false])
        #expect(await world.outbox.snapshot.isEmpty)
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
