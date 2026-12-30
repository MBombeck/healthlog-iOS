import Foundation
@testable import HealthLog
import Testing

/// The next dose against the store as it runs: the list still names the slot,
/// the take waits in the queue or came from elsewhere.
@MainActor
@Suite("Next dose: what the store knows beats what the list says", .serialized)
struct NextDoseOfflineTests {
    /// Noon on the account's clock; the dose at 14:00 is open, the list names it.
    private func afternoon() async throws -> (world: WatchWorld, slot: Date) {
        let world = try await WatchWorld()
        let slot = world.today(hour: 14)
        world.server.today = [WatchWorld.row("r-14", at: slot)]
        try await world.seedMedications()
        await world.store.load(force: true)
        var medication = WatchWorld.daily(hour: 14)
        medication.nextDueAt = slot
        world.store.medications = [medication]
        return (world, slot)
    }

    @Test("taken offline: every surface moves on, and the undo brings the slot back")
    func offline() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        #expect(world.store.dueMedications.first?.nextDueAt == slot)

        world.server.isOffline = true
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-14", status: .taken)
        #expect(world.store.medications.first?.nextDueAt == slot, "the list itself is as it was read")
        #expect(world.store.dueMedications.first?.nextDueAt == slot.addingTimeInterval(24 * 3600))
        #expect(world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))

        try await world.store.undoIntakeMark(#require(undo))
        #expect(world.store.dueMedications.first?.nextDueAt == slot)
        #expect(!world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))
    }

    /// A server before 1.49.0 files a late take at its slot and counts from there.
    @Test(
        "every seven days, the dose of two days ago taken offline: seven days from today; the undo brings the old date back",
        arguments: [true, false]
    )
    func rollingLateOffline(keepsLateTakes: Bool) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        await world.openCapabilities(keepsLateTakes ? [.alreadyTaken] : [])
        let due = world.today(hour: 9 - 48), clock = TimeOfDay(hour: 9, minute: 0)
        let medication = Medication(
            id: "m1", name: "Trulicity", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .rolling(intervalDays: 7),
                timesOfDay: [clock],
                windowStart: clock
            )]),
            lastTakenAt: world.today(hour: 9 - 9 * 24), nextDueAt: due, nextDueOverdue: true
        )
        world.server.today = []
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        world.store.medications = [medication]
        #expect(world.store.dueMedications.first?.nextDueAt == due)

        world.server.isOffline = true
        let dose = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: due)
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: dose, status: .taken)
        #expect(world.store.dueMedications.first?.nextDueAt == world.today(hour: 9 + (keepsLateTakes ? 7 : 5) * 24))
        #expect(world.store.dueMedications.first?.hasOpenOverdueDose == false)

        try await world.store.undoIntakeMark(#require(undo))
        #expect(world.store.dueMedications.first?.nextDueAt == due)
    }

    /// The Live Activity reads the store on every change and folds the ledger
    /// in while it does. The take was still in the ledger, so the row the undo
    /// had opened was taken again, and its reminder stayed silent.
    @Test("an undo offline stays open although the Live Activity reads along")
    func undoWithTheLiveActivity() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        let store = world.store
        store.onIntakesDidChange = { [weak store] in _ = store?.liveActivityIntakes() }
        world.server.isOffline = true
        let (_, undo) = await store.markIntakeQuickReturningUndo(intakeId: "r-14", status: .taken)
        #expect(store.todayIntakes.first?.status == .taken)
        try await store.undoIntakeMark(#require(undo))
        #expect(store.todayIntakes.first?.status == .pending)
        #expect(!store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))
    }

    @Test("taken with a connection, undone and read again without one: the dose stays open, after a restart too")
    func undoneAndReadAgainOffline() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        await world.openCapabilities()
        let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-14", status: .taken)
        await world.settle()
        #expect(outcome == .success)
        #expect(world.store.todayIntakes.first?.status == .taken)

        world.server.isOffline = true
        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        await world.store.load(force: true)
        #expect(world.store.todayIntakes.map(\.status) == [.pending])
        #expect(!world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))

        let next = try await world.restarted()
        await next.store.load(force: true)
        #expect(next.store.todayIntakes.map(\.status) == [.pending])
        #expect(!next.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))
    }

    @Test(
        "a dose taken early and deleted while the delete waits: its slot is next again; an extra dose opens none",
        arguments: [true, false]
    )
    func deletedInTheQueue(isExtra: Bool) async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        let filed = isExtra ? slot.addingTimeInterval(-3 * 60) : slot
        let row = MedicationIntake(id: "r-14", medicationId: "m1", scheduledAt: filed, takenAt: isExtra ? filed : .now, status: .taken)
        world.store.todayIntakes = [row]
        let tomorrow = slot.addingTimeInterval(24 * 3600)
        world.store.medications[0].nextDueAt = tomorrow

        world.server.isOffline = true
        let outcome = await world.store.deleteIntake(medicationId: "m1", eventId: "r-14", seen: SeenIntake(row), slotAt: filed)
        #expect(outcome == .queued)
        #expect(world.store.dueMedications.first?.nextDueAt == (isExtra ? tomorrow : slot))
        let named = try world.store.tapDose(for: #require(world.store.dueMedications.first)).named
        #expect(named?.scheduledAt == (isExtra ? nil : slot))

        // The list says something new: its word counts.
        world.store.medications[0].nextDueAt = tomorrow.addingTimeInterval(24 * 3600)
        world.store.dropAnsweredReopenings()
        #expect(world.store.dueMedications.first?.nextDueAt == tomorrow.addingTimeInterval(24 * 3600))
    }

    @Test("the delete still waits after a restart and under a newer list: the slot stays next", arguments: [true, false])
    func deleteWaitsAfterRestart(isExtra: Bool) async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        let filed = isExtra ? slot.addingTimeInterval(-3 * 60) : slot
        let row = MedicationIntake(id: "r-14", medicationId: "m1", scheduledAt: filed, takenAt: isExtra ? filed : .now, status: .taken)
        world.store.todayIntakes = [row]
        world.server.isOffline = true
        let outcome = await world.store.deleteIntake(medicationId: "m1", eventId: "r-14", seen: SeenIntake(row), slotAt: filed)
        #expect(outcome == .queued)

        world.store.contract.reopenedSlots = []
        await world.store.load(force: true)
        world.store.todayIntakes = []
        let tomorrow = slot.addingTimeInterval(24 * 3600)
        var medication = WatchWorld.daily(hour: 14)
        medication.nextDueAt = tomorrow
        world.store.medications = [medication]
        world.store.dropAnsweredReopenings()
        #expect(world.store.dueMedications.first?.nextDueAt == (isExtra ? tomorrow : slot))
    }

    /// The dose after a take entered for nine days ago is two days behind.
    @Test("every seven days, last week's dose entered offline: this week's is overdue, on the card too, and once taken seven days on")
    func rollingEnteredForLastWeek() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let clock = TimeOfDay(hour: 9, minute: 0), day = 24
        let medication = Medication(
            id: "m1", name: "Trulicity", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .rolling(intervalDays: 7), timesOfDay: [clock], windowStart: clock
            )]),
            lastTakenAt: world.today(hour: 9 - 16 * day), notificationsEnabled: true, active: true, nextDueAt: nil
        )
        world.server.today = []
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        world.store.medications = [medication]
        world.server.isOffline = true
        let lastWeek = world.today(hour: 9 - 9 * day), thisWeek = world.today(hour: 9 - 2 * day)
        world.store.resolvedDoseLedger.record(ResolvedDose(
            medicationId: "m1", slotAt: lastWeek, takenAt: lastWeek, outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "k", awaitsUpload: true
        ))
        let due = try #require(world.store.dueMedications.first)
        #expect(due.nextDueAt == thisWeek)
        #expect(due.hasOpenOverdueDose)
        #expect(MedicationReminderRunway.plan(
            for: [due], now: .now, clock: .init(home: world.store.profileTimeZone), budget: 48
        ).runways.values.flatMap(\.doses).isEmpty, "nothing rings for a time that has passed")
    }

    /// Every seven days; the take is being deleted, the list still counts on
    /// from it. What is planned is asked of the reminders themselves.
    @Test(
        "every seven days: after a restart the dose whose delete waits is there, and its reminder; an extra dose opens none",
        arguments: [14, -30], [true, false]
    )
    func rollingDeleteWaits(slotHour: Int, isExtra: Bool) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: slotHour), clock = TimeOfDay(hour: (slotHour + 48) % 24, minute: 0)
        let filed = isExtra ? slot.addingTimeInterval(-3 * 60) : slot, takenAt = isExtra ? filed : world.today(hour: 11)
        let row = MedicationIntake(id: "r", medicationId: "m1", scheduledAt: filed, takenAt: takenAt, status: .taken)
        let later = world.today(hour: 7 * 24 + clock.hour)
        let medication = Medication(
            id: "m1", name: "Trulicity", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .rolling(intervalDays: 7), timesOfDay: [clock], windowStart: clock
            )]),
            lastTakenAt: takenAt, notificationsEnabled: true, active: true, nextDueAt: later
        )
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        world.store.todayIntakes = [row]
        world.server.isOffline = true
        _ = await world.store.deleteIntake(medicationId: "m1", eventId: "r", seen: SeenIntake(row), slotAt: filed)

        let next = try await world.restarted()
        await next.store.load(force: true)
        next.store.todayIntakes = []
        next.store.medications = [medication]
        let due = next.store.dueMedications
        #expect(due.first?.nextDueAt == (isExtra ? later : slot))
        let runway = MedicationReminderRunway.plan(
            for: due, now: .now, clock: .init(home: next.store.profileTimeZone), budget: 48
        ).runways.values.flatMap(\.doses).map(\.slot)
        if slot > .now { #expect(runway.contains(slot) == !isExtra) }
        #expect(try next.store.tapDose(for: #require(due.first)).named?.scheduledAt == (isExtra ? nil : slot))
    }

    @Test("taken on another device: the push alone moves it on")
    func elsewhere() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        world.store.resolvedDoseLedger.record(ResolvedDose(medicationId: "m1", slotAt: slot, takenAt: .now, outcome: .taken))
        #expect(world.store.dueMedications.first?.nextDueAt == slot.addingTimeInterval(24 * 3600))
    }

    @Test("taken elsewhere while the list still holds the dose open: open for nobody, until an undo is on its way")
    func openRowBesideTheLedger() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        world.store.resolvedDoseLedger.record(ResolvedDose(
            medicationId: "m1", slotAt: slot, takenAt: .now, outcome: .taken, origin: ResolvedDose.ownWriteOrigin, writeKey: "k"
        ))
        #expect(world.store.todayIntakes.map(\.status) == [.pending])
        #expect(world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))
        world.store.contract.undoingWriteKeys = ["k"]
        #expect(!world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: slot)))
    }

    @Test("a dose of another day that waits in the queue stays settled under a newer list")
    func waitingUnderNewerList() async throws {
        let (world, slot) = try await afternoon()
        defer { world.cleanUp() }
        let tomorrow = slot.addingTimeInterval(24 * 3600)
        world.store.resolvedDoseLedger.record(ResolvedDose(
            medicationId: "m1", slotAt: tomorrow, takenAt: .now, outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "k", awaitsUpload: true
        ))
        await world.store.load(force: true)
        #expect(world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: tomorrow)))
    }
}
