import Foundation
@testable import HealthLog
import Testing

// #387, #388. Part of `LateMarkTests`, whose tests run one after the
// other: the hooks they set are the process's.
extension LateMarkTests {
    // MARK: - Refused in the history (#387)

    @Test("a skip refused for a take elsewhere shows the take in the history, on the watch and in the widget")
    func refusedInHistory() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.wire()
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: world.store)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        world.server.history = [(slot, "due")]
        try await world.seedMedications()
        await world.store.load(force: true)
        let detail = MedicationDetailStore(medication: WatchWorld.daily(hour: 11), repo: world.repo)
        await detail.reloadDoseHistory()
        #expect(detail.doseHistory?.rows.map { $0.intake?.takenAt } == [nil])

        world.server.takeElsewhere(slot)
        let outcome = await world.store.markIntakeRetroactively(
            medicationId: "m1", eventId: "r-11", status: .skipped, scheduledAt: slot
        )
        #expect(world.widget().nextDose == nil, "before any reload")
        #expect(world.store.todayIntakes.map(\.status) == [.taken])
        await detail.settleHistory(after: outcome, eventId: "r-11")
        #expect(detail.doseHistory?.rows.first?.intake?.takenAt != nil)
        #expect(world.server.writes.isEmpty)
        await world.until { world.link.sent.last?.doses.map(\.isTaken) == [true] }
        #expect(world.link.sent.last?.doses.map(\.isTaken) == [true])
    }

    // MARK: - An edit that waited (#388)

    @Test("a pin released offline opens yesterday's dose again once it is sent", arguments: [true, false])
    func releasedOffline(namesTheDose: Bool) async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.wire()
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: world.store)
        world.server.today = [WatchWorld.row("late", at: late, status: .taken)]
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await world.store.load(force: true)

        world.server.isOffline = true
        if namesTheDose {
            #expect(await world.store.unpinIntake(medicationId: "m1", eventId: "late", slotAt: late) == .queued)
        } else {
            // As an older build queued it.
            let payload = OutboxQueue.Payloads.UpdateIntake(medicationId: "m1", eventId: "late", patch: .init(forceSlotInstant: .null))
            try await world.outbox.enqueue(OutboxQueue.Operation(
                kind: .updateIntake, payload: JSONEncoder.hlDefault.encode(payload), idempotencyKey: "old-2"
            ))
        }
        #expect(world.snapshot().doses.map(\.id) == ["n-8"], "the server still has the take on it")

        world.server.isOffline = false
        world.server.movesEditsTo = late.addingTimeInterval(-5 * 3600)
        world.server.history = [(late, "overdue")]
        await world.replay()
        await world.until { world.link.sent.last?.doses.count == 2 }
        #expect(world.snapshot().doses.map(\.id) == ["late", "n-8"])
        #expect(world.link.sent.last?.doses.map(\.id) == ["late", "n-8"])
    }
}
