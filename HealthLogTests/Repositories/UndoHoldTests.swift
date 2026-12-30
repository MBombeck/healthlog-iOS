import Foundation
@testable import HealthLog
import SwiftData
import Testing

/// A delete with an undo window is stored from the first tap. The window holds
/// only its request, so leaving the app in it loses nothing.
@Suite("A delete in its undo window", .serialized, .isolatedSkipRegister, .mockURLSession)
struct UndoHoldTests {
    private static let window = Duration.seconds(60)

    private func deleting(
        _ id: String,
        _ hold: UndoHold,
        on outbox: OutboxQueue
    ) async -> Task<Bool, any Error> {
        let repository = AllergiesRepository(api: WAFixture.api(), outbox: outbox)
        let task = Task { try await repository.delete(id: id, after: hold) }
        await waUntil("the delete is stored") { await !outbox.snapshot.isEmpty }
        return task
    }

    private func recordDeletes() -> WAWireLog {
        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Data(#"{"data":{"deleted":true}}"#.utf8))
        }
        return wire
    }

    @Test("stored at once, sent by nobody while the window runs")
    func storedAtOnce() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let wire = recordDeletes()
        let hold = UndoHold(window: Self.window)
        let task = await deleting("a-1", hold, on: outbox)
        #expect(await outbox.snapshot.map(\.kind) == [.deleteAllergy])
        #expect(await outbox.entities(waitingFor: .deleteAllergy) == ["a-1"])
        #expect(await outbox.waitingCount(in: outbox.snapshot) == 0, "nothing for the person to wait for")
        await WAFixture.replay(outbox: outbox).runOnce()
        #expect(wire.all.isEmpty)

        hold.release()
        #expect(try await task.value)
        #expect(wire.all.map(\.method) == ["DELETE"])
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("the app closed in the window: the next launch sends the delete once")
    func closedInTheWindow() async throws {
        let container = try OutboxStore.makeInMemory()
        let wire = recordDeletes()
        let hold = UndoHold(window: Self.window)
        let task = await deleting("a-1", hold, on: WAFixture.queue(on: container))
        let after = WAFixture.queue(on: container)
        #expect(await after.entities(waitingFor: .deleteAllergy) == ["a-1"], "the list leaves it out until then")
        let replay = WAFixture.replay(outbox: after)
        await replay.runOnce()
        await replay.runOnce()
        #expect(wire.all.map(\.path) == ["/api/allergies/a-1"])
        #expect(await after.snapshot.isEmpty)
        #expect(hold.takeBack())
        _ = await task.result
    }

    @Test("undo takes the stored delete away and nothing is ever sent")
    func undo() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let wire = recordDeletes()
        let hold = UndoHold(window: Self.window)
        let task = await deleting("a-1", hold, on: outbox)
        #expect(hold.takeBack())
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await outbox.snapshot.isEmpty)
        await WAFixture.replay(outbox: outbox).runOnce()
        #expect(wire.all.isEmpty)
    }

    @Test("too late for an undo once the window is over")
    func undoTooLate() {
        let hold = UndoHold(window: Self.window)
        hold.release()
        #expect(!hold.takeBack())
    }

    @Test("a record made offline: its delete waits behind the create, and undo keeps the record")
    func recordMadeOffline() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let offline = AllergiesRepository(api: WAFailingAPI(error: .offline), outbox: outbox)
        await #expect(throws: HLError.offline) {
            _ = try await offline.create(
                AllergyCreate(substance: "Penicillin", category: .medication), clientEntityId: "optimistic-1"
            )
        }
        let hold = UndoHold(window: Self.window)
        let task = Task { try await offline.delete(id: "optimistic-1", after: hold) }
        await waUntil("the delete is stored") { await outbox.snapshot.count == 2 }
        #expect(hold.takeBack())
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await outbox.snapshot.map(\.kind) == [.createAllergy])
    }

    @Test("signed out in the window: the delete stays with its account and nothing goes out")
    func signedOut() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let wire = recordDeletes()
        let hold = UndoHold(window: Self.window)
        let task = await deleting("a-1", hold, on: outbox)
        hold.postpone()
        await #expect(throws: HLError.offline) { try await task.value }
        #expect(wire.all.isEmpty)
        #expect(await outbox.snapshot.map(\.ownerUserID) == [WAFixture.owner])
    }

    /// Signed out within the window of a record made offline: the delete was
    /// thrown away with the undo's, and the record came back.
    @Test("a record made offline, deleted, signed out: both stay stored, in order")
    func offlineRecordSignedOut() async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let offline = AllergiesRepository(api: WAFailingAPI(error: .offline), outbox: outbox)
        await #expect(throws: HLError.offline) {
            _ = try await offline.create(
                AllergyCreate(substance: "Penicillin", category: .medication), clientEntityId: "optimistic-1"
            )
        }
        let hold = UndoHold(window: Self.window)
        let task = Task { try await offline.delete(id: "optimistic-1", after: hold) }
        await waUntil("the delete is stored") { await outbox.snapshot.count == 2 }
        hold.postpone()
        await #expect(throws: HLError.offline) { try await task.value }
        #expect(await outbox.snapshot.map(\.kind) == [.createAllergy, .deleteAllergy])
    }

    /// The queue keeps a change of a record whose older change still waits
    /// without trying to send it (`OutboxQueue+WriteOrder.swift`). The window
    /// holds that row just the same.
    @Test("an edit still waits: the delete keeps its window, undo takes it away", arguments: [true, false])
    func behindAnOlderEdit(undone: Bool) async throws {
        let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
        let offline = AllergiesRepository(api: WAFailingAPI(error: .offline), outbox: outbox)
        await #expect(throws: HLError.offline) { _ = try await offline.update(id: "a-1", AllergyPatch(reaction: .set("Ausschlag"))) }
        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return req.httpMethod == "DELETE"
                ? WAFixture.reply(req, 200, Data(#"{"data":{"deleted":true}}"#.utf8)) : WAFixture.reply(req, 200, WAFixture.allergyCreated)
        }
        let hold = UndoHold(window: Self.window)
        let online = AllergiesRepository(api: WAFixture.api(), outbox: outbox)
        let task = Task { try await online.delete(id: "a-1", after: hold) }
        await waUntil("the delete is stored") { await outbox.snapshot.count == 2 }
        await waUntil("the window was asked for") { hold.wasAsked }
        await WAFixture.replay(outbox: outbox).runOnce()
        #expect(!wire.all.contains { $0.method == "DELETE" }, "nothing leaves inside the window")

        if undone {
            #expect(hold.takeBack())
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            hold.release()
            await #expect(throws: HLError.network(.writeCancelled)) { try await task.value }
        }
        await WAFixture.replay(outbox: outbox).runOnce()
        #expect(wire.all.count { $0.method == "DELETE" } == (undone ? 0 : 1))
        #expect(await outbox.snapshot.isEmpty)
    }

    @Test("signing out does not wait for a server that never answers")
    @MainActor
    func signOutIsNotHeldUp() async {
        let deletes = UndoableDeletes()
        let (silence, end) = AsyncStream.makeStream(of: Never.self)
        deletes.start("a-1", for: 60) { hold in
            try await hold.wait()
            for await _ in silence {}
        } refused: { _ in }
        let began = ContinuousClock.now
        await deletes.sendNow(waitingAtMost: .milliseconds(100))
        #expect(ContinuousClock.now - began < .seconds(20))
        end.finish()
    }
}
