import Foundation
@testable import HealthLog
import Testing

/// **#366 — a skip or "later" that comes after the dose was taken**, from
/// the wrist, a reminder or the outbox, against the app's own store, outbox
/// and repository (``WatchWorld``). Whatever happens, the server keeps the
/// take. `keepsTakes` is a server from 1.49.0 on, which refuses a skip that
/// names a taken slot; an older one writes it.
@MainActor
@Suite("A late skip never takes a take back (#366)", .serialized)
struct LateSkipTests {
    /// Noon, the 11:00 dose is open in the phone's list.
    private func noon(keepsTakes: Bool = true) async throws -> (world: WatchWorld, slot: Date) {
        let world = try await WatchWorld()
        let slot = world.today(hour: 11)
        world.server.keepsTakes = keepsTakes
        if keepsTakes { await world.openCapabilities() }
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        world.server.history = [(slot, "due")]
        try await world.seedMedications()
        await world.store.load(force: true)
        return (world, slot)
    }

    // MARK: - From the wrist

    @Test(
        "a dose taken from the widget is not skipped or put off by an older tap on the wrist",
        arguments: [IntakeStatus.skipped, .snoozed], [true, false]
    )
    func widgetTake(status: IntakeStatus, isOnline: Bool) async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        // The widget writes past the store, whose row stays open.
        try await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: slot, status: .taken)
        #expect(world.store.todayIntakes.first?.status == .pending)
        world.server.isOffline = !isOnline

        let outcome = await AppContainer.handleWatchMark(
            intakeId: "r-11", status: status, at: .now.addingTimeInterval(-1200), in: world.store
        )
        #expect(outcome == .failed)
        #expect(world.server.writes.map(\.status) == ["taken"])
        #expect(world.server.holds(at: slot) == "taken")
        #expect(world.store.resolvedDoseLedger.read().map(\.wasTaken) == [true])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test(
        "a dose taken on the web is not skipped or put off from the wrist, though the phone's list says open",
        arguments: [IntakeStatus.skipped, .snoozed], [true, false]
    )
    func webTake(status: IntakeStatus, keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        world.server.takeElsewhere(slot)
        let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: status, at: .now, in: world.store)
        #expect(outcome == .failed)
        #expect(world.server.writes.isEmpty)
        #expect(world.store.todayIntakes.first?.status == .taken, "and the phone knows it now")
    }

    @Test("a skip from the wrist does not follow a take that is being written on the phone", arguments: [true, false])
    func takeUnderWay(keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        // The wrist asks, and the phone is tapped while the answer comes.
        world.server.todayDelay = .milliseconds(120)
        world.server.writeDelay = .milliseconds(120)
        async let wrist = AppContainer.handleWatchMark(intakeId: "r-11", status: .skipped, at: .now, in: world.store)
        try await Task.sleep(for: .milliseconds(60))
        async let phone = world.store.markIntakeQuick(intakeId: "r-11", status: .taken)
        let outcomes = await (wrist, phone)
        #expect(outcomes.0 == .failed)
        #expect(outcomes.1 == .success)
        #expect(world.server.writes.map(\.status) == ["taken"])
        #expect(world.server.holds(at: slot) == "taken")
    }

    @Test("without a server answer a skip from the wrist is not saved, and nothing waits", arguments: [IntakeStatus.skipped, .snoozed])
    func offline(status: IntakeStatus) async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        world.server.takeElsewhere(slot)
        world.server.isOffline = true
        let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: status, at: .now, in: world.store)
        #expect(outcome == .failed)
        #expect(await world.outbox.snapshot.isEmpty)
        world.server.isOffline = false
        await world.replay()
        #expect(world.server.holds(at: slot) == "taken")
    }

    @Test("an open dose is still skipped and put off from the wrist", arguments: [IntakeStatus.skipped, .snoozed], [true, false])
    func openDose(status: IntakeStatus, keepsTakes: Bool) async throws {
        let (world, _) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: status, at: .now, in: world.store)
        #expect(outcome == .saved)
        #expect(world.server.writes.map(\.status) == [status.rawValue])
        #expect(world.store.todayIntakes.first?.status == status)
    }

    @Test("yesterday's late dose is asked about before a skip", arguments: ["taken", "overdue", nil], [true, false])
    func yesterday(state: String?, isReloaded: Bool) async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        await world.openCapabilities()
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.server.today = [WatchWorld.row("late", at: late)]
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        world.crossMidnight()
        if isReloaded {
            world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
            world.server.history = [(late, "overdue")]
            await world.store.load(force: true)
        }
        // Since then it was taken on the web, is open, or nobody can say.
        world.server.history = state.map { [(late, $0)] }

        let outcome = await AppContainer.handleWatchMark(
            intakeId: "late", status: .skipped, at: .now, dose: WatchDoseRef(medicationID: "m1", slot: late), in: world.store
        )
        #expect(outcome == (state == "overdue" ? .saved : .failed))
        #expect(world.server.writes.map(\.status) == (state == "overdue" ? ["skipped"] : []))
    }

    // MARK: - From the phone, and from its outbox

    enum Surface: String, CaseIterable { case card, notification, history, form }

    private func skip(_ surface: Surface, _ slot: Date, in world: WatchWorld) async {
        switch surface {
        case .card:
            _ = await world.store.markIntakeQuick(intakeId: "r-11", status: .skipped)
        case .notification:
            _ = try? await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: slot, status: .skipped)
        case .history:
            world.server.today = []
            _ = await world.store.markIntakeRetroactively(medicationId: "m1", eventId: "late", status: .skipped, scheduledAt: slot)
        case .form:
            _ = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: true, scheduledFor: slot)
        }
    }

    @Test("a skip that waited offline is dropped when the dose was taken meanwhile", arguments: Surface.allCases, [true, false])
    func queuedSkip(surface: Surface, keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        world.server.isOffline = true
        await skip(surface, slot, in: world)
        #expect(await world.outbox.snapshot.count == 1)

        world.server.isOffline = false
        world.server.takeElsewhere(slot)
        await world.replay()
        #expect(world.server.holds(at: slot) == "taken")
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty, "there is nothing left to deliver")
        #expect(await world.outbox.deadLetterCount == 0)
        #expect(world.store.resolvedDoseLedger.read().map(\.wasTaken) == [true], "and no surface says skipped or open")
    }

    @Test("a skip that waited for an open dose goes out", arguments: Surface.allCases, [true, false])
    func queuedSkipOfAnOpenDose(surface: Surface, keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        world.server.isOffline = true
        await skip(surface, slot, in: world)
        world.server.isOffline = false
        await world.replay()
        #expect(world.server.writes.map(\.status) == ["skipped"])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a skip on the phone does not reach a take its list does not show yet", arguments: Surface.allCases, [true, false])
    func onlineSkip(surface: Surface, keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        world.server.takeElsewhere(slot)
        await skip(surface, slot, in: world)
        #expect(world.server.holds(at: slot) == "taken")
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a skip an older build queued by its row does not take a take back either")
    func legacyQueuedSkip() async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        let body = MedicationsRepository.IntakeUpdate(intakeId: "r-11", status: "skipped", takenAt: .now)
        try await world.outbox.enqueue(OutboxQueue.Operation(
            kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(body), idempotencyKey: "old-1"
        ))
        world.server.takeElsewhere(slot)
        await world.replay()
        #expect(world.server.holds(at: slot) == "taken")
        #expect(await world.outbox.snapshot.isEmpty)
    }

    // MARK: - A take the server recorded on its own

    @Test("a dose the server ticked off by itself is skipped from the wrist, where the server guards real takes")
    func automaticTake() async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: slot, status: .taken, via: "AUTO")]
        let later = await AppContainer.handleWatchMark(intakeId: "r-11", status: .snoozed, at: .now, in: world.store)
        #expect(later == .failed, "putting off never touches it")
        let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: .skipped, at: .now, in: world.store)
        #expect(outcome == .saved)
        #expect(world.server.writes.map(\.status) == ["skipped"])
        #expect(world.store.todayIntakes.first?.status == .skipped)
    }

    @Test("but not over a real take, nor on a server that would write it over one", arguments: [true, false])
    func automaticTakeThenARealOne(keepsTakes: Bool) async throws {
        let (world, slot) = try await noon(keepsTakes: keepsTakes)
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: slot, status: .taken, via: "AUTO")]
        await world.store.load(force: true)
        if keepsTakes { world.server.takeElsewhere(slot) }
        // The tap is older than the list, so the list is not asked for again.
        let outcome = await AppContainer.handleWatchMark(
            intakeId: "r-11", status: .skipped, at: .now.addingTimeInterval(-60), in: world.store
        )
        #expect(outcome == .failed)
        #expect(world.server.writes.isEmpty)
        #expect(world.server.holds(at: slot) == "taken")
    }

    @Test("a sign-out while the server is asked ends the skip")
    func signedOutMeanwhile() async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        await world.openCapabilities()
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.server.today = [WatchWorld.row("late", at: late)]
        world.server.history = [(late, "overdue")]
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        world.crossMidnight()
        world.server.today = []
        await world.store.load(force: true)
        world.server.todayDelay = .milliseconds(150)
        async let wrist = AppContainer.handleWatchMark(
            intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: late), status: .skipped, at: .now,
            dose: WatchDoseRef(medicationID: "m1", slot: late), in: world.store
        )
        try await Task.sleep(for: .milliseconds(60))
        world.store.clearOnLogout()
        #expect(await wrist == .failed)
        #expect(world.server.writes.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    // MARK: - On purpose

    @Test("a take the person changes to skipped is changed, online and from the outbox", arguments: [true, false], [true, false])
    func onPurpose(isOnline: Bool, inHistory: Bool) async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        world.server.takeElsewhere(slot)
        await world.store.load(force: true)
        world.server.isOffline = !isOnline
        if inHistory {
            _ = await world.store.markIntakeRetroactively(
                medicationId: "m1", eventId: "r-11", status: .skipped, scheduledAt: slot,
                seen: SeenIntake(takenAt: .now, skipped: false, syncVersion: nil)
            )
        } else {
            _ = await world.store.markIntakeQuick(intakeId: "r-11", status: .skipped)
        }
        world.server.isOffline = false
        await world.replay()
        #expect(world.server.writes.map(\.status) == ["skipped"])
        #expect(world.server.holds(at: slot) == "skipped")
    }

    @Test("offline, the last word in the history counts: taken, then skipped")
    func lastWordInHistory() async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        world.server.isOffline = true
        for status in [IntakeStatus.taken, .skipped] {
            // The history shows the dose as open both times.
            _ = await world.store.markIntakeRetroactively(medicationId: "m1", eventId: "r-11", status: status, scheduledAt: slot)
        }
        world.server.isOffline = false
        await world.replay()
        #expect(world.server.writes.map(\.status) == ["taken", "skipped"])
        #expect(world.server.holds(at: slot) == "skipped")
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("undoing a take of a skipped dose puts the skip back")
    func undoneTake() async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        await world.openCapabilities([.statusAlreadyTaken, .editPrecondition])
        world.server.today = [WatchWorld.row("r-11", at: slot, status: .skipped)]
        await world.store.load(force: true)
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-11", status: .taken)
        try await world.store.undoIntakeMark(#require(undo))
        #expect(world.server.writes.map(\.status) == ["taken", "skipped"])
        #expect(world.server.holds(at: slot) == "skipped")
    }

    /// The queued write asks before it goes out. The person's own take, the one
    /// it takes back, must not count as "already taken".
    @Test("the same undo without a connection: the skip goes out later, unless someone took the dose since", arguments: [false, true])
    func undoneTakeOffline(takenSince: Bool) async throws {
        let (world, slot) = try await noon()
        defer { world.cleanUp() }
        await world.openCapabilities([.statusAlreadyTaken, .editPrecondition])
        world.server.today = [WatchWorld.row("r-11", at: slot, status: .skipped)]
        world.server.history = [(slot, "skipped")]
        await world.store.load(force: true)
        let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-11", status: .taken)
        #expect(outcome == .success)
        world.server.isOffline = true
        try await world.store.undoIntakeMark(#require(undo))
        #expect(await world.outbox.snapshot.map(\.kind) == [.updateIntake])
        #expect(world.store.todayIntakes.first?.status == .skipped)

        if takenSince {
            try await Task.sleep(for: .milliseconds(1100))
            world.server.takeElsewhere(slot)
        }
        world.server.isOffline = false
        await world.replay()
        #expect(world.server.holds(at: slot) == (takenSince ? "taken" : "skipped"))
        #expect(world.server.writes.map(\.status) == (takenSince ? ["taken"] : ["taken", "skipped"]))
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("undoing a skip that was written by its slot names the write it takes back")
    func undoneSkip() async throws {
        let (world, _) = try await noon()
        defer { world.cleanUp() }
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-11", status: .skipped)
        try await world.store.undoIntakeMark(#require(undo))
        #expect(world.server.deletes == ["expectedIdempotencyKey"])
        #expect(world.store.todayIntakes.first?.status == .pending)
    }
}
