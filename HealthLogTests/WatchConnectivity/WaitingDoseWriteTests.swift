import Foundation
@testable import HealthLog
import Testing

/// **A skip that waited in the outbox for days** (#385), against the app's
/// own store, outbox and repository.
@MainActor
@Suite("A skip that waited for days (#385)", .serialized)
struct WaitingDoseWriteTests {
    /// Three days ago a skip was queued by the id of its row. Today's list has
    /// no such row, and the ledger has long forgotten the write.
    private func skipFromEarlier(_ state: String?, naming: Bool) async throws -> WatchWorld {
        let world = try await WatchWorld()
        let slot = world.today(hour: 11).addingTimeInterval(-3 * 24 * 3600)
        world.server.history = state.map { [(slot, $0)] } ?? []
        // Only the older build's skip has to look for its medication.
        world.server.listsMedications = !naming
        var body = MedicationsRepository.IntakeUpdate(intakeId: "late", status: "skipped", takenAt: slot.addingTimeInterval(600))
        if naming { body.dose = .init(medicationId: "m1", slotAt: slot) }
        try await world.outbox.enqueue(OutboxQueue.Operation(
            kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(body), idempotencyKey: "old-1"
        ))
        return world
    }

    @Test("it goes out when the dose is still untaken, and not over a take", arguments: ["overdue", "taken"], [true, false])
    func skipOfAnEarlierDay(state: String, naming: Bool) async throws {
        let world = try await skipFromEarlier(state, naming: naming)
        defer { world.cleanUp() }
        await world.replay()
        #expect(world.server.writes.map(\.status) == (state == "taken" ? [] : ["skipped"]))
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("a row that was taken and moved to another time meanwhile keeps its take")
    func skipOfAMovedRow() async throws {
        let world = try await skipFromEarlier("overdue", naming: true)
        defer { world.cleanUp() }
        let slot = try #require(world.server.history?.first?.slot)
        // The slot is open again, and the row stands on the next day, taken.
        world.server.history = [(slot, "overdue"), (slot.addingTimeInterval(2 * 24 * 3600), "taken")]
        await world.replay()
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a row no history knows is not written on the chance")
    func skipOfAnUnknownRow() async throws {
        let world = try await skipFromEarlier(nil, naming: false)
        defer { world.cleanUp() }
        await world.replay()
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.deadLetterCount == 1, "and it stands among the undelivered entries")
    }

    @Test("while the server cannot say, it goes on waiting")
    func skipWithoutAnAnswer() async throws {
        let world = try await skipFromEarlier("overdue", naming: false)
        defer { world.cleanUp() }
        world.server.listsMedications = false
        await world.replay()
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.snapshot.count == 1)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("a skip queued on the card carries its dose, and never sends it")
    func queuedSkipNamesItsDose() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        try await world.seedMedications()
        await world.store.load(force: true)
        world.server.isOffline = true
        _ = await world.store.markIntakeQuick(intakeId: "r-11", status: .skipped)
        let queued = try #require(await world.outbox.snapshot.first)
        let body = try JSONDecoder.hlDefault.decode(MedicationsRepository.IntakeUpdate.self, from: queued.payload)
        #expect(body.dose == .init(medicationId: "m1", slotAt: slot))
    }
}
