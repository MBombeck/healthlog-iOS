import Foundation
@testable import HealthLog
import Testing

/// **#364, #366 — a late dose after midnight, and a take that is taken
/// back while the phone has no list**, against the app's own store, cache and
/// repository (``WatchWorld``).
@MainActor
@Suite("Watch doses: the late dose after midnight, and takes that do not stay (#366)", .serialized)
struct WatchDoseNightTests {
    /// 23:something, a dose from 22:30 still open.
    private func evening() async throws -> (world: WatchWorld, late: Date) {
        let world = try await WatchWorld(hour: 23)
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.wire()
        world.server.today = [WatchWorld.row("late", at: late)]
        // On the plan at 23:30 once the day has turned (``WatchWorld/crossMidnight()``).
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        world.store.doseConfirmation.asOf = Date.now.addingTimeInterval(-600)
        return (world, late)
    }

    /// Midnight passed, the new day's list is read.
    private func morning(_ world: WatchWorld) async {
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await world.store.load(force: true)
        await world.settle()
    }

    @Test("a late dose whose list was read long before it is shown as unsure, not left out")
    func lateDoseFromAnOldList() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        let evening = late.addingTimeInterval(-5 * 3600)
        world.store.doseConfirmation.asOf = evening
        await morning(world)

        #expect(world.snapshot().doses.map(\.id) == ["late", "n-8"])
        #expect(world.glance() == .unknown, "\(world.glance())")
        #expect(world.link.sent.last?.doses.map(\.id) == ["late", "n-8"], "and that is what went out")
        let dose = try #require(world.snapshot().doses.first)
        #expect(dose.isActionable)
        #expect(dose.asOf == evening)
    }

    @Test("a late dose from a list read before its time is not vouched for by the new day's list")
    func lateDoseFromBeforeItsTime() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.store.doseConfirmation.asOf = late.addingTimeInterval(-3600)
        await morning(world)
        #expect(world.glance() == .unknown, "\(world.glance())")

        // The server is asked about it, and says it is open.
        world.server.history = [(late, "overdue")]
        await world.store.load(force: true)
        await world.settle()
        #expect(world.snapshot().nextOpenDose()?.id == "late")
        #expect(world.link.sent.last?.doses.first?.asOf ?? .distantPast > late)
    }

    @Test(
        "a late dose taken elsewhere is gone after midnight, on the watch and the phone widget",
        arguments: ["taken", "skipped"], [true, false]
    )
    func lateDoseTakenElsewhere(state: String, inOneRequest: Bool) async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        if inOneRequest, let defaults = world.store.contract.doseDays?.defaults {
            world.store.beyondToday.routeDefaults = defaults
            ResolvedSlotsRoute.record([ResolvedSlotsRoute.featureKey], defaults: defaults)
        }
        world.server.history = [(late, state)]
        await morning(world)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])
        #expect(world.link.sent.last?.doses.map(\.id) == ["n-8"])
        #expect(world.widget().nextDose == nil, "\(String(describing: world.widget().nextDose))")
    }

    @Test("a late dose ticked off while the server is asked about it stays taken")
    func tapDuringTheQuestion() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.history = [(late, "overdue")]
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        world.server.todayDelay = .milliseconds(150)
        let load = Task { await world.store.load(force: true) }
        await world.until { world.store.hasListOfToday }
        world.deliver(WatchAction(
            kind: .markIntake(intakeId: "late", status: .taken, at: .now), dose: WatchDoseRef(medicationID: "m1", slot: late)
        ))
        await load.value
        await world.until { !world.server.writes.isEmpty }
        world.coordinator.doseWasRecorded() // the app's hook on every own write
        await world.until { world.link.sent.last?.doses.map(\.id) == ["n-8"] }
        #expect(world.link.sent.last?.doses.map(\.id) == ["n-8"])
        #expect(world.server.writes.map(\.status) == ["taken"])
        await world.store.load(force: true)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])
    }

    @Test("a sign-out leaves nothing of the kept lists behind")
    func signOutClears() async throws {
        let (world, _) = try await evening()
        defer { world.cleanUp() }
        await morning(world)
        let ledger = try #require(world.store.contract.doseDays)
        #expect(ledger.read().before != nil)
        world.store.clearOnLogout()
        #expect(ledger.read() == DoseDayLedger.Days())
        #expect(world.store.openDosesOfDayBefore().isEmpty)
    }

    @Test("an evening dose without a row of its own is kept too, and asked about")
    func lateDoseFromThePlan() async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        world.wire()
        world.store.derivedIntakeSynthesisEnabledProvider = { true }
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))
        await world.store.load(force: true)
        await morning(world)
        let late = world.today(hour: 0).addingTimeInterval(-1800)
        #expect(world.snapshot().doses.map(\.scheduledAt) == [
            late,
            world.today(hour: 8),
            world.today(hour: 8).addingTimeInterval(1800),
            world.today(hour: 23).addingTimeInterval(1800)
        ])
    }

    @Test("a late dose taken before midnight stays taken in the next process", arguments: [true, false])
    func restartAfterMidnight(online: Bool) async throws {
        let (world, _) = try await evening()
        defer { world.cleanUp() }
        world.server.isOffline = !online
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .taken)
        world.server.isOffline = false
        if online {
            // Not seconds ago: the next answer about today cuts the entry.
            let key = try #require(world.store.resolvedDoseLedger.read().first?.writeKey)
            world.store.resolvedDoseLedger.settleOwnWrite(writeKey: key, landed: true, now: .now.addingTimeInterval(-60))
        }
        // A landed take drops the cached plan, which a real launch reads again.
        try await world.seedMedications(WatchWorld.daily(hours: [8, 23], minute: 30))

        let next = try await world.restarted()
        next.wire()
        await morning(next)
        #expect(next.snapshot().doses.map(\.id) == ["n-8"])
        #expect(next.widget().nextDose == nil, "\(String(describing: next.widget().nextDose))")

        // And in the one after that, which reads another list first.
        let third = try await next.restarted()
        third.wire()
        await third.store.load(force: true)
        #expect(third.widget().nextDose == nil, "\(String(describing: third.widget().nextDose))")
    }

    @Test("a take that was never saved does not hide the late dose after midnight")
    func givenUpAfterMidnight() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        world.server.isOffline = true
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .taken)
        world.server.isOffline = false
        await morning(world)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"], "it waits, so it counts")

        let entry = try #require(world.store.resolvedDoseLedger.read().first { $0.isSameSlot(medicationId: "m1", slotAt: late) })
        try world.store.resolvedDoseLedger.settleOwnWrite(writeKey: #require(entry.writeKey), landed: false)
        #expect(world.snapshot().doses.map(\.id) == ["late", "n-8"])
    }

    @Test(
        "a skip or later tapped before midnight and delivered after it never overwrites the take",
        arguments: [IntakeStatus.skipped, .snoozed]
    )
    func takeOfYesterdayStands(status: IntakeStatus) async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        _ = await world.store.markIntakeQuick(intakeId: "late", status: .taken)
        await morning(world)

        let outcome = await AppContainer.handleWatchMark(
            intakeId: "late", status: status, at: late.addingTimeInterval(300), dose: WatchDoseRef(medicationID: "m1", slot: late),
            in: world.store
        )
        #expect(outcome == .failed)
        #expect(world.server.writes.map(\.status) == ["taken"])
        #expect(!world.store.resolvedDoseLedger.read().map(\.wasTaken).contains(false))
    }

    @Test("a dose taken elsewhere for another day is not skipped from an old picture")
    func takeOfAnotherDayStands() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11))]
        await world.store.load(force: true)
        let tomorrow = world.today(hour: 11).addingTimeInterval(24 * 3600)
        let id = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: tomorrow)
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: tomorrow)
        let outcome = await AppContainer.handleWatchMark(intakeId: id, status: .skipped, at: .now, in: world.store)
        #expect(outcome == .failed)
        #expect(world.server.writes.isEmpty)
    }

    @Test(
        "a take the phone takes back, or gives up, while it has no list is open again on the watch",
        arguments: ["undo", "discard", "restart"]
    )
    func offlineTakenBack(way: String) async throws {
        var world = try await WatchWorld()
        defer { world.cleanUp() }
        let morning = world.today(hour: 11)
        let dose = WatchSnapshot.Dose(
            id: "ahead", medicationName: "Lisinopril", doseText: "", scheduledAt: morning, isTaken: false, isActionable: true,
            isInjection: false, medicationID: "m1"
        )
        world.link.before = WatchSnapshot(
            doses: [dose], scheduledCount: 1, takenCount: 0, recentMoodScore: nil, signedIn: true,
            generatedAt: Date.now.addingTimeInterval(-14 * 3600), dosesAsOf: Date.now.addingTimeInterval(-14 * 3600),
            ownerHash: WatchOwnerHash.of(userID: "account-a"), extras: WatchSnapshotExtras(upcomingDoses: [dose])
        )
        world.server.isOffline = true
        world.wire()
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(
            intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: morning), status: .taken
        )
        world.coordinator.doseWasRecorded()
        await world.until { world.link.sent.last?.takenCount == 1 }
        #expect(world.link.sent.last?.extras?.upcomingDoses?.map(\.isTaken) == [true])

        let key = try #require(world.store.resolvedDoseLedger.read().first?.writeKey)
        if way == "undo" {
            try await world.store.undoIntakeMark(#require(undo))
        } else {
            if way == "restart" {
                world = try await world.restarted()
                world.wire()
            }
            world.store.resolvedDoseLedger.settleOwnWrite(writeKey: key, landed: false)
            world.coordinator.doseWasGivenUp()
        }
        await world.until { world.link.sent.last?.takenCount == 0 }
        let sent = try #require(world.link.sent.last)
        #expect(sent.doses.map(\.isActionable) == [true])
        #expect(sent.doses.map(\.isTaken) == [false])
        #expect(sent.takenCount == 0)
        #expect(sent.extras?.upcomingDoses == [dose], "as if it had never been tapped")
    }
}
