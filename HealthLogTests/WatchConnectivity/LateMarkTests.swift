import Foundation
@testable import HealthLog
import Testing

/// **#366 — what the watch, the widget and the Live Activity say after a
/// dose was marked in the history, given up by the outbox, or taken before
/// midnight.** The hooks are the app's own (`wireWatchOwnDoses`). They stay in
/// place after a test: each calls the one before it and holds nothing.
@MainActor
@Suite("Watch, widget and Live Activity after a late mark (#366)", .serialized)
struct LateMarkTests {
    /// 23:something with a dose from 22:30, 23:30 on the clock of the next day.
    private func evening(late state: IntakeStatus = .pending) async throws -> (world: WatchWorld, late: Date) {
        let world = try await WatchWorld(hour: 23)
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.wire()
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: world.store)
        world.server.today = [WatchWorld.row("late", at: late, status: state)]
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        return (world, late)
    }

    private func morning(_ world: WatchWorld) async {
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await world.store.load(force: true)
        await world.settle()
    }

    /// The dose the Lock Screen would show now.
    private func liveActivity(_ world: WatchWorld) -> MedicationLiveActivityPlan.DoseActivity? {
        MedicationLiveActivityPlan.doseToSurface(
            medications: [WatchWorld.daily(hour: 23, minute: 30)], intakes: world.store.liveActivityIntakes(), now: .now,
            calendar: world.calendar
        )
    }

    // MARK: - Marked in the history after midnight

    @Test(
        "yesterday's dose marked after midnight is gone from the watch and the widget at once",
        arguments: [IntakeStatus.taken, .skipped], [true, false]
    )
    func markedInHistory(status: IntakeStatus, isOnline: Bool) async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.history = [(late, "overdue")]
        await morning(world)
        #expect(world.snapshot().nextOpenDose()?.id == "late", "open, and the server said so")

        world.server.isOffline = !isOnline
        let outcome = await world.store.markIntakeRetroactively(
            medicationId: "m1", eventId: "late", status: status, scheduledAt: late
        )
        await world.settle()
        #expect(outcome == (isOnline ? .success : .queued))
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])
        #expect(world.link.sent.last?.doses.map(\.id) == ["n-8"], "and the watch was told")
        #expect(world.widget().nextDose == nil, "\(String(describing: world.widget().nextDose))")
        #expect(liveActivity(world) == nil)
        #expect(world.store.knowsTake(medicationId: "m1", slotAt: late) == (status == .taken))
    }

    @Test("a dose logged in the form for yesterday, offline, is not named as open")
    func loggedInTheForm() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        await morning(world)
        world.server.isOffline = true
        let outcome = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: false, scheduledFor: late)
        await world.settle()
        #expect(outcome == .queued)
        #expect(world.link.sent.last?.doses.map(\.id) == ["n-8"])
    }

    // MARK: - Given up

    @Test("a mark in the history the server refuses later opens yesterday's dose again")
    func historyMarkGivenUp() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.history = [(late, "overdue")]
        await morning(world)
        world.server.isOffline = true
        _ = await world.store.markIntakeRetroactively(medicationId: "m1", eventId: "late", status: .taken, scheduledAt: late)
        world.server.isOffline = false
        world.server.refusesWrites = true
        await world.replay()
        await world.settle()
        #expect(world.link.sent.last?.doses.map(\.id) == ["late", "n-8"])
    }

    @Test("a take that is given up is open again, also when the reload fails and midnight comes", arguments: [true, false])
    func givenUpWithoutReload(afterMidnight: Bool) async throws {
        let (world, _) = try await evening()
        defer { world.cleanUp() }
        world.server.isOffline = true
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .taken)
        await world.settle()
        #expect(world.link.sent.last?.doses.map(\.isTaken) == [true])
        #expect(world.link.sent.last?.doses.map(\.isUnsynced) == [true], "the watch can open it again")

        world.server.isOffline = false
        world.server.refusesWrites = true
        world.server.refusesReads = true
        await world.replay()
        await world.settle()
        #expect(world.store.todayIntakes.map(\.status) == [.pending])
        #expect(world.link.sent.last?.doses.map(\.isActionable) == [true])
        if afterMidnight {
            world.server.refusesReads = false
            await morning(world)
            #expect(world.snapshot().doses.map(\.id) == ["late", "n-8"])
        }
    }

    @Test("a change from taken to skipped that is given up leaves the dose taken, never open")
    func givenUpSkipOverATake() async throws {
        let (world, _) = try await evening(late: .taken)
        defer { world.cleanUp() }
        world.server.isOffline = true
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .skipped)
        #expect(world.store.todayIntakes.map(\.status) == [.skipped])
        world.server.isOffline = false
        world.server.refusesWrites = true
        await world.replay()
        #expect(world.store.todayIntakes.map(\.status) == [.taken])
        #expect(world.store.resolvedDoseLedger.read().isEmpty)
    }

    @Test("a skip from the card that is refused for a take elsewhere shows the take at once", arguments: [true, false])
    func refusedSkipOnTheCard(keepsTakes: Bool) async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.keepsTakes = keepsTakes
        if keepsTakes { await world.openCapabilities() }
        world.server.isOffline = true
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .skipped)
        #expect(world.store.todayIntakes.map(\.status) == [.skipped])
        world.server.isOffline = false
        world.server.takeElsewhere(late)
        await world.replay()
        await world.settle()
        #expect(world.store.todayIntakes.map(\.status) == [.taken], "without a reload")
        #expect(world.link.sent.last?.doses.map(\.isTaken) == [true])
        #expect(world.server.holds(at: late) == "taken")
        #expect(world.server.writes.isEmpty)
    }

    // MARK: - The app's own hooks

    @Test("a dose taken from the widget reaches the watch through the app's own wiring, and leaves it when given up")
    func widgetTakeThroughTheWiring() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.isOffline = true
        _ = try? await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: late, status: .taken)
        await world.settle()
        #expect(world.link.sent.last?.doses.map(\.isTaken) == [true])

        world.server.isOffline = false
        world.server.refusesWrites = true
        world.server.refusesReads = true
        await world.replay()
        await world.settle()
        #expect(world.link.sent.last?.doses.map(\.isTaken) == [false])
        #expect(world.link.sent.last?.doses.map(\.isActionable) == [true])
    }

    // MARK: - The Live Activity after midnight

    @Test("a dose taken before midnight does not come back to the Lock Screen after it", arguments: [IntakeStatus.taken, .skipped])
    func liveActivityAfterMidnight(state: IntakeStatus) async throws {
        let (world, _) = try await evening(late: state)
        defer { world.cleanUp() }
        await morning(world)
        #expect(liveActivity(world) == nil, "\(String(describing: liveActivity(world)))")
    }

    @Test("one still open stays there")
    func openLiveActivityAfterMidnight() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        await morning(world)
        #expect(liveActivity(world)?.scheduledFireDate == late)
    }

    // MARK: - The lists of the last process

    @Test("what the last process knew is found although the account's zone comes late")
    func zoneComesLate() async throws {
        let (world, _) = try await evening(late: .taken)
        defer { world.cleanUp() }
        await world.settle()
        let next = try await world.restarted()
        world.crossMidnight()
        let zone = next.store.profileTimeZoneProvider
        // The device is half a day behind the account.
        next.store.profileTimeZoneProvider = { TimeZone(secondsFromGMT: zone().secondsFromGMT() - 6 * 3600) ?? .gmt }
        #expect(next.store.openDosesOfDayBefore().isEmpty)
        next.store.keepDoseDays()
        next.store.profileTimeZoneProvider = zone
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await next.store.load(force: true)
        #expect(next.store.resolvedDosesOfOtherDays().contains { $0.id == "late" && $0.status == .taken })
        #expect(next.widget().nextDose == nil, "\(String(describing: next.widget().nextDose))")
    }
}
