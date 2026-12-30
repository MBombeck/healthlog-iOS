import Foundation
@testable import HealthLog
import Testing

/// Tomorrow's dose taken today, against the store as it runs: what counts is
/// whether the phone rings for it (``ReminderDesk``).
@MainActor
@Suite("Reminders after a dose of tomorrow is taken back", .serialized)
struct ReminderAfterUndoTests {
    private struct Evening {
        let world: WatchWorld
        let desk: ReminderDesk
        let tomorrow: Date
        let medication: Medication
        let ledger: ResolvedBeyondTodayLedger
    }

    /// Today's dose is done, tomorrow's is planned. `weekly`: the plan has
    /// tomorrow's weekday alone (Saturday for Sunday). At noon tomorrow's at
    /// eight is too far ahead for a take to mean it (``DoseTakeRule``);
    /// `isInReach`: 23 hours, and four in the morning.
    private func evening(weekly: Bool, isInReach: Bool = false) async throws -> Evening {
        let world = try await WatchWorld(hour: isInReach ? 23 : 12), hour = isInReach ? 4 : 8
        let tomorrow = world.today(hour: 24 + hour)
        let clock = TimeOfDay(hour: hour, minute: 0)
        let weekday = try #require(Weekday(rawValue: world.calendar.component(.weekday, from: tomorrow) - 1))
        let medication = Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: weekly ? .weekdays([weekday]) : .daily, timesOfDay: [clock], windowStart: clock
            )]),
            notificationsEnabled: true, active: true
        )
        world.server.today = weekly ? [] : [WatchWorld.row("r-8", at: world.today(hour: hour), status: .taken)]
        try await world.seedMedications(medication)
        let ledger = try ResolvedBeyondTodayLedger(defaults: #require(world.store.contract.doseDays?.defaults))
        let desk = ReminderDesk(medications: [medication], now: .now, clock: .init(home: world.store.profileTimeZone))
        let evening = Evening(world: world, desk: desk, tomorrow: tomorrow, medication: medication, ledger: ledger)
        await start(world, evening)
        #expect(desk.rings("m1", at: tomorrow) == 1)
        return evening
    }

    /// The hooks of the app, with the desk in place of the notification center.
    private func start(_ world: WatchWorld, _ evening: Evening) async {
        let store = world.store
        store.beyondTodayLedger = evening.ledger
        AppContainer.wireWatchOwnDoses(watch: world.coordinator, medicationsStore: store)
        store.onIntakesDidChange = { [weak store] in
            guard let store else { return }
            evening.desk.pass(store.knownForReopening(), now: .now)
        }
        await store.load(force: true)
        store.medications = [evening.medication]
        store.onIntakesDidChange?()
    }

    @Test(
        "taken and taken back: tomorrow's reminder is there again, with and without a connection",
        arguments: [true, false],
        [true, false]
    )
    func takenBack(weekly: Bool, isOnline: Bool) async throws {
        let evening = try await evening(weekly: weekly, isInReach: true), world = evening.world
        defer { world.cleanUp() }
        world.server.isOffline = !isOnline
        let id = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: evening.tomorrow)
        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: id, status: .taken)
        await world.settle()
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0)
        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
    }

    @Test("twenty hours ahead it is an extra dose: tomorrow's still rings, once", arguments: [true, false], [true, false])
    func extraDose(weekly: Bool, isOnline: Bool) async throws {
        let evening = try await evening(weekly: weekly), world = evening.world
        defer { world.cleanUp() }
        world.server.isOffline = !isOnline
        let id = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: evening.tomorrow)
        let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: id, status: .taken)
        await world.settle()
        #expect(outcome == (isOnline ? .success : .queued))
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
    }

    @Test("logged in the form for tomorrow and deleted again")
    func form() async throws {
        let evening = try await evening(weekly: true), world = evening.world
        defer { world.cleanUp() }
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: evening.tomorrow)
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0)
        let row = MedicationIntake(id: "late", medicationId: "m1", scheduledAt: evening.tomorrow, takenAt: .now, status: .taken)
        world.server.isOffline = true
        _ = await world.store.deleteIntake(medicationId: "m1", eventId: "late", seen: SeenIntake(row), slotAt: evening.tomorrow)
        await world.settle()
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
    }

    @Test("a write that is given up opens the reminder, also when the app was started in between", arguments: [true, false])
    func givenUp(restarts: Bool) async throws {
        let evening = try await evening(weekly: false), world = evening.world
        defer { world.cleanUp() }
        let dose = OwnDoseWrite.Dose(medicationId: "m1", slots: [evening.tomorrow], taken: true)
        await OwnDoseWrite.onRecorded?(dose)
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0)
        let next = restarts ? try await world.restarted() : world
        if restarts {
            await start(next, evening)
            #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0, "a start does not remind of a dose that is taken")
        }
        OwnDoseWrite.onGivenUp?(dose, false)
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
    }

    @Test("taken, the app started again, then taken back")
    func takenBackAfterRestart() async throws {
        let evening = try await evening(weekly: false), world = evening.world
        defer { world.cleanUp() }
        world.store.noteResolvedSlot(medicationId: "m1", slotAt: evening.tomorrow)
        let next = try await world.restarted()
        await start(next, evening)
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0)
        next.store.forgetTake(MedicationsStore.IntakeTakenBack(medicationId: "m1"), slotAt: evening.tomorrow)
        next.store.onIntakesDidChange?()
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 1)
    }

    @Test("entered in the form without a connection: silent at once, and the server's other word brings it back", arguments: [true, false])
    func formOffline(serverAgrees: Bool) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 13), later = world.today(hour: 18), medication = WatchWorld.daily(hours: [13, 18])
        world.server.today = [WatchWorld.row("r-13", at: slot), WatchWorld.row("r-18", at: later)]
        try await world.seedMedications(medication)
        let ledger = try ResolvedBeyondTodayLedger(defaults: #require(world.store.contract.doseDays?.defaults))
        let desk = ReminderDesk(medications: [medication], now: .now, clock: .init(home: world.store.profileTimeZone))
        await start(world, Evening(world: world, desk: desk, tomorrow: slot, medication: medication, ledger: ledger))
        world.server.isOffline = true
        let outcome = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: false)
        #expect(outcome == .queued)
        #expect(world.store.todayIntakes.first { $0.id == "r-13" }?.status == .taken)
        #expect(desk.rings("m1", at: slot) == 0)
        #expect(desk.rings("m1", at: later) == 1)
        let noted = try #require(world.store.resolvedDoseLedger.read().first)
        #expect(noted.slotAt == slot && noted.isAwaitingUpload)
        guard !serverAgrees else { return }
        world.store.resolvedDoseLedger.settleOwnWrite(writeKey: noted.writeKey ?? "", landed: false)
        OwnDoseWrite.onGivenUp?(.init(medicationId: "m1", slots: [slot], taken: true), false)
        #expect(desk.rings("m1", at: slot) == 1)
    }

    @Test("a slot a read named is not opened by a write that was given up")
    func readSlotStays() async throws {
        let evening = try await evening(weekly: true), world = evening.world
        defer { world.cleanUp() }
        evening.ledger.write([.init(medicationId: "m1", scheduledAt: evening.tomorrow, wasTaken: true)])
        let next = try await world.restarted()
        await start(next, evening)
        next.store.reopenGivenUp(.init(medicationId: "m1", slots: [evening.tomorrow], taken: true), replacedTake: false)
        #expect(evening.desk.rings("m1", at: evening.tomorrow) == 0)
    }

    /// The hook of the app asks for all of it, not for today's list alone.
    @Test("the app's hook passes on what the store knows")
    func hook() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Stores/AppContainer+ReminderCompletion.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(source.contains("let known = medicationsStore.knownForReopening()"))
        #expect(source.contains("MedicationReminderReopen.advance(known, now: .now)"))
    }
}
