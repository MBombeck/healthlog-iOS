import Foundation
@testable import HealthLog
import Testing

/// A tap shortly past midnight, against the store as it runs.
@MainActor
@Suite("Taken at 00:10: last evening's dose", .serialized)
struct PastMidnightTapTests {
    /// 23:something with 22:30 open; then the new day, whose list has 22:30 again.
    private func pastMidnight() async throws -> (world: WatchWorld, late: Date) {
        let world = try await WatchWorld(hour: 23)
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.server.today = [WatchWorld.row("late", at: late)]
        try await world.seedMedications(WatchWorld.daily(hour: 22, minute: 30))
        await world.store.load(force: true)
        world.server.history = [(late, "overdue")]
        world.crossMidnight()
        world.server.today = [WatchWorld.row("tonight", at: world.today(hour: 22).addingTimeInterval(1800))]
        await world.store.load(force: true)
        await world.settle()
        return (world, late)
    }

    @Test("the tap means the evening's slot and leaves tonight's open; the undo opens it again")
    func tap() async throws {
        let (world, late) = try await pastMidnight()
        defer { world.cleanUp() }
        let medication = WatchWorld.daily(hour: 22, minute: 30)
        let row = try #require(world.store.tapDose(for: medication).recorded)
        #expect(row.scheduledAt == late)

        let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: row.id, status: .taken)
        await world.settle()
        #expect(outcome == .success)
        #expect(world.store.openDosesOverMidnight().isEmpty)
        #expect(world.store.derivedTodayIntakes.first { $0.id == "tonight" }?.status == .pending)
        guard case let .ask(tonight) = world.store.tapDose(for: medication) else {
            Issue.record("tonight's dose is not taken by a second tap")
            return
        }
        #expect(tonight.id == "tonight")

        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        #expect(world.store.tapDose(for: medication).recorded?.scheduledAt == late)
    }

    @Test("last evening's with an own grace of eight hours: taken until it counts as missed, still shown after that")
    func longGrace() async throws {
        let (world, late) = try await pastMidnight()
        defer { world.cleanUp() }
        // The zone moved on by an hour to turn the day, and the plan with it.
        let clocks = [7, 23].map { TimeOfDay(hour: $0, minute: 30) }, morning = late.addingTimeInterval(8 * 3600)
        let medication = Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: clocks.map {
                ScheduleEntry(cadence: .daily, timesOfDay: [$0], reminderGraceMinutes: 8 * 60, windowStart: $0)
            }),
            notificationsEnabled: true, active: true
        )
        world.store.medications = [medication]
        world.store.todayIntakes.append(WatchWorld.row("morning", at: morning))
        for (hours, isMeant) in [(3.0, true), (5.0, false)] {
            let now = late.addingTimeInterval(hours * 3600)
            #expect(world.store.openDosesOverMidnight(now: now).map(\.scheduledAt) == [late], "on show")
            #expect(world.store.openDosesOverMidnight(now: now, isMeant: true).isEmpty != isMeant)
        }
        #expect(world.store.tapDose(for: medication, now: late.addingTimeInterval(6.5 * 3600)).named?.scheduledAt == morning)
    }

    @Test("23:00, today is done: the tap takes tomorrow's four o'clock dose, offline too, and only once; the undo opens it")
    func beforeMidnight() async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        world.wire()
        world.server.today = [
            WatchWorld.row("r-4", at: world.today(hour: 4), status: .taken), WatchWorld.row(
                "r-22",
                at: world.today(hour: 22),
                status: .taken
            )
        ]
        let medication = WatchWorld.daily(hours: [4, 22])
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        let early = world.today(hour: 28)
        let row = try #require(world.store.tapDose(for: medication).recorded)
        #expect(row.scheduledAt == early)

        world.server.isOffline = true
        let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: row.id, status: .taken)
        await world.settle()
        #expect(outcome == .queued)
        #expect(world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: early)))
        guard case let .ask(next) = world.store.tapDose(for: medication) else {
            Issue.record("a second tap asks about tomorrow evening's")
            return
        }
        #expect(next.scheduledAt == world.today(hour: 46))

        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        #expect(world.store.tapDose(for: medication).recorded?.scheduledAt == early)
    }

    @Test(
        "23:30, noon still open: the tap means midnight's dose, taken or skipped, offline too, and noon stays open",
        arguments: [IntakeStatus.taken, .skipped], [true, false]
    )
    func dueAtMidnight(status: IntakeStatus, isOnline: Bool) async throws {
        let world = try await WatchWorld(hour: 23)
        defer { world.cleanUp() }
        world.wire()
        world.server.today = [
            WatchWorld.row("r-0", at: world.today(hour: 0), status: .taken), WatchWorld.row("r-12", at: world.today(hour: 12))
        ]
        let medication = WatchWorld.daily(hours: [0, 12]), midnight = world.today(hour: 24)
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        #expect(world.store.tapDose(for: medication, now: midnight.addingTimeInterval(-70 * 60)).recorded?.id == "r-12")
        let now = midnight.addingTimeInterval(-600)
        let row = try #require(world.store.tapDose(for: medication, now: now).recorded)
        #expect(row.scheduledAt == midnight)
        if Date.now >= midnight.addingTimeInterval(-3600) {
            #expect(await world.store.spokenTapDose(medicationId: "m1").recorded?.scheduledAt == midnight)
        }
        world.server.isOffline = !isOnline
        _ = await world.store.markIntakeQuick(intakeId: row.id, status: status)
        await world.settle()
        #expect(world.store.plannerResolvedSlots.contains(.init(medicationId: "m1", scheduledAt: midnight)))
        #expect(world.store.tapDose(for: medication, now: now).recorded?.id == "r-12")
    }

    @Test(
        "08:00 forgotten, 12:00 to come: ten o'clock means the morning's, eleven the noon's, whatever the button",
        arguments: [10, 11], [IntakeStatus.taken, .skipped, .snoozed]
    )
    func forgottenMorning(hour: Int, status: IntakeStatus) async throws {
        let world = try await WatchWorld(hour: hour)
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-8", at: world.today(hour: 8)), WatchWorld.row("r-12", at: world.today(hour: 12))]
        var medication = WatchWorld.daily(hours: [8, 12])
        medication.nextDueAt = world.today(hour: 8)
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        world.store.medications = [medication]

        let row = try #require(world.store.tapDose(for: medication).recorded)
        #expect(row.id == (hour == 10 ? "r-8" : "r-12"))
        #expect(await world.store.markIntakeQuick(intakeId: row.id, status: status) == .success)
        #expect(world.server.writes.map(\.status) == [status.rawValue])
        #expect(world.store.todayIntakes.first { $0.id != row.id }?.status == .pending)
        // Right after the take the next tap asks: the line names noon, and
        // "Taken" on it opens the sheet.
        let asks = hour == 10 && status == .taken
        let line = try #require(world.store.todayMedicationCandidates.first)
        // A snoozed dose is still the one that is meant.
        let isMorning = (hour == 10) == (status == .snoozed)
        #expect(line.tapSlot == (asks ? nil : world.today(hour: isMorning ? 8 : 12)))
        #expect(!asks || line.nextDueAt == world.today(hour: 12))
        #expect((world.store.nextTakeableDose() == nil) == asks)
    }

    /// Before 1.49.0 the server gets the slot as the time of a late take.
    @Test(
        "taken a moment ago: the next tap asks about the coming dose, offline too; taken back it is meant again",
        arguments: [true, false], [true, false]
    )
    func secondTap(isOnline: Bool, keepsLateTakes: Bool) async throws {
        let world = try await WatchWorld(hour: 8)
        defer { world.cleanUp() }
        world.wire()
        await world.openCapabilities(keepsLateTakes ? [.alreadyTaken] : [])
        world.server.today = [WatchWorld.row("r-8", at: world.today(hour: 8)), WatchWorld.row("r-12", at: world.today(hour: 12))]
        let medication = WatchWorld.daily(hours: [8, 12])
        try await world.seedMedications(medication)
        await world.store.load(force: true)
        world.server.isOffline = !isOnline
        let morning = try #require(world.store.tapDose(for: medication).recorded)
        #expect(morning.id == "r-8")

        let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: morning.id, status: .taken)
        await world.settle()
        if world.today(hour: 12).timeIntervalSinceNow > 3600 {
            guard case let .ask(noon) = world.store.tapDose(for: medication) else {
                Issue.record("a second tap books nothing")
                return
            }
            #expect(noon.id == "r-12")
        }
        #expect(world.store.tapDose(for: medication, now: .now.addingTimeInterval(16 * 60)).recorded?.id == "r-12")

        // What the server says once it has deleted the take.
        world.server.today = [WatchWorld.row("r-8", at: world.today(hour: 8)), WatchWorld.row("r-12", at: world.today(hour: 12))]
        try await world.store.undoIntakeMark(#require(undo))
        await world.settle()
        #expect(world.store.lastTake(of: "m1") == nil)
        #expect(world.store.tapDose(for: medication).recorded?.scheduledAt == morning.scheduledAt)
    }

    @Test("the list still names a take that was taken back: it is not the last one")
    func takenBackAfterTheList() async throws {
        let world = try await WatchWorld(hour: 8)
        defer { world.cleanUp() }
        let take = Date.now.addingTimeInterval(-60)
        var medication = WatchWorld.daily(hours: [8, 12])
        medication.lastTakenAt = take
        world.store.medications = [medication]
        #expect(world.store.lastTake(of: "m1") == take)
        world.store.contract.lastTakeAtUndo["m1"] = take
        #expect(world.store.lastTake(of: "m1") == nil)
        medication.lastTakenAt = take.addingTimeInterval(30)
        world.store.medications = [medication]
        #expect(world.store.lastTake(of: "m1") == take.addingTimeInterval(30), "a newer answer counts")
    }

    @Test("Saturday 00:10, Monday to Friday: Friday's dose is named, not \"all taken\"")
    func noDoseToday() async throws {
        let (world, late) = try await pastMidnight()
        defer { world.cleanUp() }
        world.server.today = []
        await world.store.load(force: true)
        await world.settle()
        let line = world.store.todayMedicationLine()
        guard case .confirmed = world.store.todayState else {
            Issue.record("the day without a dose is read")
            return
        }
        #expect(line.isFromLastEvening)
        #expect(world.store.nextTakeableDose()?.scheduledAt == late)
    }

    @Test("Home's list and the intake sheet hold the evening's dose, the day's count does not")
    func lists() async throws {
        let (world, late) = try await pastMidnight()
        defer { world.cleanUp() }
        let earlier = world.store.openDosesOverMidnight()
        let snapshot = AnstehendeEinnahmenSheet.makeSnapshot(
            todayIntakes: world.store.derivedTodayIntakes, medications: world.store.medications, earlier: earlier,
            now: .now, calendar: world.calendar
        )
        #expect(snapshot.rows.map(\.intake.scheduledAt).contains(late))
        #expect(snapshot.totalCount == 1)
        let options = MedicationQuickIntakeOptions.resolve(
            medications: world.store.medications, intakes: earlier + world.store.derivedTodayIntakes, now: .now,
            timeZone: world.calendar.timeZone
        )
        #expect(options.due.map(\.intake.scheduledAt) == [late])
    }

    @Test("taken on the web before midnight: nothing is left of it")
    func takenElsewhere() async throws {
        let (world, late) = try await pastMidnight()
        defer { world.cleanUp() }
        world.store.resolvedDoseLedger.record(ResolvedDose(medicationId: "m1", slotAt: late, takenAt: late, outcome: .taken))
        #expect(world.store.openDosesOverMidnight().isEmpty)
    }
}
