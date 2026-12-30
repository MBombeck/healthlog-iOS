import Foundation
@testable import HealthLog
import Testing

/// **#366 — a dose logged in the form that is open again.** The phone
/// remembers the slot a form entry was for. When the take then moves to
/// another dose, or is deleted elsewhere, the server's list says the slot is
/// open, and the widget, the Live Activity, the watch and "skip" follow it.
@MainActor
@Suite("A dose whose take moved away or was deleted is named again (#366)", .serialized)
struct MovedTakeTests {
    enum Way: String, CaseIterable { case correctedTime, releasedPin, deletedOnTheWeb }
    enum Skip: String, CaseIterable { case card, wrist }

    /// Noon, the open 11:00 dose is logged in the form.
    private func logged(namesSlots: Bool = false) async throws -> (world: WatchWorld, slot: Date) {
        let world = try await WatchWorld()
        let slot = world.today(hour: 11)
        await world.openCapabilities()
        world.server.keepsTakes = true
        world.server.namesSlots = namesSlots
        world.wire()
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        world.server.history = [(slot, "due")]
        try await world.seedMedications()
        await world.store.load(force: true)
        #expect(world.widget().nextDose != nil)
        let outcome = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: false, scheduledFor: slot)
        #expect(outcome == .success)
        #expect(world.widget().nextDose == nil, "taken, before any reload")
        await world.store.load(force: true)
        #expect(world.store.todayIntakes.map(\.status) == [.taken])
        return (world, slot)
    }

    private func liveActivity(_ world: WatchWorld) -> MedicationLiveActivityPlan.DoseActivity? {
        MedicationLiveActivityPlan.doseToSurface(
            medications: [WatchWorld.daily(hour: 11)], intakes: world.store.liveActivityIntakes(), now: .now, calendar: world.calendar
        )
    }

    private func reopen(_ way: Way, slot: Date, in world: WatchWorld) async {
        world.server.movesEditsTo = slot.addingTimeInterval(-13 * 3600)
        switch way {
        case .correctedTime:
            _ = await world.store.editIntakeTakenAt(
                medicationId: "m1", eventId: "r-11", takenAt: slot.addingTimeInterval(-13 * 3600), slotAt: slot
            )
        case .releasedPin:
            _ = await world.store.unpinIntake(medicationId: "m1", eventId: "r-11", slotAt: slot)
        case .deletedOnTheWeb:
            world.server.today = [WatchWorld.row("r-11", at: slot)]
            // An answer later than the ledger's margin drops its entry.
            world.store.resolvedDoseLedger.forgetSlot(medicationId: "m1", slotAt: slot)
        }
        await world.store.load(force: true)
        await world.settle()
    }

    @Test("it is named again, and can be skipped", arguments: Way.allCases, Skip.allCases)
    func namedAgain(way: Way, skip: Skip) async throws {
        for namesSlots in [true, false] {
            let (world, slot) = try await logged(namesSlots: namesSlots)
            defer { world.cleanUp() }
            await reopen(way, slot: slot, in: world)
            #expect(world.store.todayIntakes.map(\.status) == [.pending])
            #expect(world.widget().nextDose != nil)
            #expect(liveActivity(world)?.scheduledFireDate == slot)
            #expect(world.snapshot().nextOpenDose()?.id == "r-11")
            #expect(!world.store.plannerResolvedSlots.contains { $0.scheduledAt == slot }, "and it is reminded of")

            let written = world.server.writes.count
            switch skip {
            case .card:
                #expect(await world.store.markIntakeQuick(intakeId: "r-11", status: .skipped) == .success)
            case .wrist:
                let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: .skipped, at: .now, in: world.store)
                #expect(outcome == .saved)
            }
            #expect(world.server.writes.dropFirst(written).map(\.status) == ["skipped"])
        }
    }

    @Test("a corrected time that stays on the dose changes nothing", arguments: [true, false])
    func staysOnTheDose(namesSlots: Bool) async throws {
        let (world, slot) = try await logged(namesSlots: namesSlots)
        defer { world.cleanUp() }
        let outcome = await world.store.editIntakeTakenAt(
            medicationId: "m1", eventId: "r-11", takenAt: slot.addingTimeInterval(600), slotAt: slot
        )
        #expect(outcome == .success)
        #expect(world.widget().nextDose == nil)
        #expect(liveActivity(world) == nil)
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: slot))
    }

    @Test("the dose the take moved to is done at once")
    func movedToAnOpenDose() async throws {
        let (world, slot) = try await logged()
        defer { world.cleanUp() }
        let evening = slot.addingTimeInterval(-13 * 3600)
        #expect(!world.store.knowsTake(medicationId: "m1", slotAt: evening))
        await reopen(.correctedTime, slot: slot, in: world)
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: evening))
    }

    @Test("a dose of another day keeps its note, for today's list has no row for it")
    func otherDay() async throws {
        let (world, slot) = try await logged()
        defer { world.cleanUp() }
        let tomorrow = slot.addingTimeInterval(24 * 3600)
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: tomorrow)
        await world.store.load(force: true)
        #expect(world.store.resolvedDosesOfOtherDays().contains { $0.scheduledAt == tomorrow })
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: tomorrow))
    }

    @Test("a list asked for before the dose was logged does not open it again")
    func listFromBefore() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        try await world.seedMedications()
        await world.store.load(force: true)
        world.server.todayDelay = .milliseconds(150)
        let load = Task { await world.store.load(force: true) }
        try await Task.sleep(for: .milliseconds(50))
        _ = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: false, scheduledFor: slot)
        await load.value
        #expect(world.widget().nextDose == nil, "\(String(describing: world.widget().nextDose))")
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: slot))
    }

    @Test("the list on the disk, read before the take was known, does not open it again")
    func listFromTheDisk() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        try await world.seedMedications()
        await world.store.load(force: true)
        let reads = world.server.todayReads
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: slot)
        await world.store.load(force: false)
        #expect(world.server.todayReads == reads, "answered from the disk")
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: slot))
        #expect(world.widget().nextDose == nil)

        await world.store.load(force: true)
        #expect(!world.store.knowsTake(medicationId: "m1", slotAt: slot), "the server was asked after it")
    }

    @Test("a load that joins an earlier request gets that request's age")
    func listOfAnEarlierRequest() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        try await world.seedMedications()
        await world.store.load(force: true)
        let reads = world.server.todayReads
        world.server.todayDelay = .milliseconds(400)
        let first = Task { await world.store.load(force: true) }
        while world.server.todayReads == reads {
            try await Task.sleep(for: .milliseconds(2))
        }
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: slot)
        await world.store.load(force: true)
        await first.value
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: slot))
        #expect(world.widget().nextDose == nil)
    }

    @Test("what the last process noted follows today's list too")
    func afterARestart() async throws {
        let (world, slot) = try await logged()
        defer { world.cleanUp() }
        let kept = try #require(world.store.contract.doseDays?.defaults)
        ResolvedBeyondTodayLedger(defaults: kept).write(world.store.beyondToday.slots)
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        // The write dropped the cached medications.
        try await world.seedMedications()
        let next = try await world.restarted()
        next.store.beyondTodayLedger = ResolvedBeyondTodayLedger(defaults: kept)
        #expect(next.store.knowsTake(medicationId: "m1", slotAt: slot), "until the server says otherwise")
        await next.store.load(force: true)
        #expect(next.widget().nextDose != nil)
        #expect(ResolvedBeyondTodayLedger(defaults: kept).read().isEmpty)
    }

    @Test("yesterday's dose whose pin is released after midnight is asked about", arguments: ["overdue", "taken"])
    func yesterday(state: String) async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.wire()
        world.server.today = [WatchWorld.row("late", at: late, status: .taken)]
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await world.store.load(force: true)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])

        // Released, it is open again, unless another take is on it.
        world.server.movesEditsTo = late.addingTimeInterval(-5 * 3600)
        _ = await world.store.unpinIntake(medicationId: "m1", eventId: "late", slotAt: late)
        world.server.history = [(late, state)]
        await world.store.load(force: true)
        await world.settle()
        #expect(world.snapshot().doses.map(\.id) == (state == "taken" ? ["n-8"] : ["late", "n-8"]))
        #expect(world.link.sent.last?.doses.map(\.id) == (state == "taken" ? ["n-8"] : ["late", "n-8"]))
    }
}
