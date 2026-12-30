import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// **The form without a connection cannot say which dose it is for.** The
/// take goes out without one, and this phone settles the dose the plan gives
/// it, but only where no other can be meant.
@Suite("A take entered without a connection", .serialized)
struct TakeWithoutSlotTests {
    private static let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// December 2026.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)) ?? .distantPast
    }

    private static func medication(
        _ times: [(Int, Int)], cadence: Cadence = .daily, lastTakenAt: Date? = nil, due: Date? = nil, createdAt: Date = at(1, 0)
    ) -> Medication {
        let clocks = times.map { TimeOfDay(hour: $0.0, minute: $0.1) }
        return Medication(
            id: "med-1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(cadence: cadence, timesOfDay: clocks, windowStart: clocks[0])]),
            lastTakenAt: lastTakenAt, notificationsEnabled: true, active: true, createdAt: createdAt, nextDueAt: due
        )
    }

    private static func slot(
        of medication: Medication, takenAt: Date, settled: [Date] = [], knownFrom: Date = at(9, 0), now: Date? = nil
    ) -> Date? {
        MedicationsStore.certainSlot(
            of: medication, takenAt: takenAt, rows: [],
            settled: settled.map { MedicationSettledDose(medicationId: "med-1", slotAt: $0, takenAt: $0) },
            timeZone: berlin, now: now ?? takenAt
        ) { $0 >= knownFrom }
    }

    @Test("on time and late: the dose of the plan, early only within the hour")
    func plain() {
        let two = Self.medication([(8, 0), (20, 0)])
        #expect(Self.slot(of: two, takenAt: Self.at(10, 8, 5)) == Self.at(10, 8))
        #expect(Self.slot(of: two, takenAt: Self.at(10, 11)) == Self.at(10, 8), "late")
        #expect(Self.slot(of: two, takenAt: Self.at(10, 19, 50)) == Self.at(10, 20), "the morning's is still open")
        let morning = [Self.at(10, 8)]
        #expect(Self.slot(of: two, takenAt: Self.at(10, 19), settled: morning) == Self.at(10, 20), "an hour early")
        #expect(Self.slot(of: two, takenAt: Self.at(10, 18, 59), settled: morning) == nil, "the server may call it an extra dose")
        #expect(Self.slot(of: two, takenAt: Self.at(10, 17), settled: morning) == nil, "three hours early: it still reminds")
        #expect(Self.slot(of: two, takenAt: Self.at(10, 9), settled: [Self.at(10, 8)]) == nil, "eleven hours ahead")
        #expect(Self.slot(of: two, takenAt: Self.at(10, 21), settled: [Self.at(10, 8), Self.at(10, 20)]) == nil, "all done")
    }

    @Test("two open doses within the hour: none, but the exact minute says it")
    func closeTogether() {
        let close = Self.medication([(8, 0), (8, 30)])
        #expect(Self.slot(of: close, takenAt: Self.at(10, 8, 16)) == nil)
        #expect(Self.slot(of: close, takenAt: Self.at(10, 8, 45)) == nil)
        #expect(Self.slot(of: close, takenAt: Self.at(10, 8, 30)) == Self.at(10, 8, 30))
        #expect(Self.slot(of: close, takenAt: Self.at(10, 8, 35), settled: [Self.at(10, 8)]) == Self.at(10, 8, 30))
    }

    @Test("over midnight: last evening's dose, as long as its day is known")
    func overMidnight() {
        let late = Self.medication([(8, 0), (23, 30)])
        #expect(Self.slot(of: late, takenAt: Self.at(10, 0, 10), settled: [Self.at(9, 8)]) == Self.at(9, 23, 30))
        #expect(Self.slot(of: late, takenAt: Self.at(10, 0, 10), knownFrom: Self.at(10, 0)) == nil)
        #expect(Self.slot(of: late, takenAt: Self.at(10, 8), knownFrom: Self.at(10, 0)) == Self.at(10, 8))
        #expect(Self.slot(of: late, takenAt: Self.at(10, 23), settled: [Self.at(10, 8)]) == Self.at(10, 23, 30))
    }

    @Test("a take from before the medication was added, an as-needed one and a plan read in part name none")
    func doubt() {
        let added = Self.medication([(8, 0), (12, 0)], createdAt: Self.at(10, 10))
        #expect(Self.slot(of: added, takenAt: Self.at(10, 8, 5), now: Self.at(10, 10, 5)) == nil)
        #expect(Self.slot(of: Self.medication([(8, 0)], cadence: .asNeeded), takenAt: Self.at(10, 8)) == nil)
    }

    @Test("every seven days: on its day the dose, two days early none")
    func rolling() {
        let weekly = Self.medication([(8, 0)], cadence: .rolling(intervalDays: 7), lastTakenAt: Self.at(3, 8), due: Self.at(10, 8))
        #expect(Self.slot(of: weekly, takenAt: Self.at(10, 9, 30)) == Self.at(10, 8))
        #expect(Self.slot(of: weekly, takenAt: Self.at(8, 9), knownFrom: Self.at(7, 0)) == nil)
    }

    @Test("a take without a dose moves a rolling plan on")
    func rollingCountsOn() {
        let weekly = Self.medication([(8, 0)], cadence: .rolling(intervalDays: 7), lastTakenAt: Self.at(3, 8), due: Self.at(10, 8))
        let take = MedicationSettledDose(medicationId: "med-1", slotAt: Self.at(8, 9), takenAt: Self.at(8, 9), isExtra: true)
        let moved = MedicationNextDose.settling(weekly, doses: [take], timeZone: Self.berlin, now: Self.at(8, 9), serverNamesDose: true)
        #expect(moved.nextDueAt == Self.at(15, 8))
    }

    // MARK: - The queue

    /// What the store hears, in order.
    @MainActor
    private final class Heard {
        var lines: [String] = []

        init() {
            OwnDoseWrite.onRecorded = { [weak self] in self?.note("done", $0) }
            OwnDoseWrite.onGivenUp = { [weak self] dose, _ in self?.note("open", dose) }
        }

        /// Other suites write doses of other days at the same time.
        private func note(_ what: String, _ dose: OwnDoseWrite.Dose) {
            guard dose.slots.allSatisfy({ (at(9, 0) ... at(12, 0)).contains($0) }) else { return }
            lines.append("\(what) \(dose.slots.map(\.timeIntervalSince1970))")
        }

        func stop() {
            OwnDoseWrite.onRecorded = nil
            OwnDoseWrite.onGivenUp = nil
        }
    }

    private struct World {
        let server = IntakeServer()
        let outbox: OutboxQueue
        let repo: MedicationsRepository
        let ledger = ResolvedDoseLedger(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))

        init() throws {
            outbox = try OutboxQueue(testContainer: OutboxStore.makeInMemory(), currentOwnerProvider: { "user-1" })
            repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ledger)
        }

        func enter(planned: Date?, extra: Bool = false) async {
            server.set(down: .offline)
            _ = try? await repo.logIntakeReturningSlot(
                medicationId: "med-1", scheduledFor: nil, takenAt: at(10, 8, 5), skipped: false, extraDose: extra, plannedSlot: planned
            )
            server.set()
        }

        func pass() async {
            await OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: repo,
                currentUserProvider: { "user-1" }
            ).runOnce()
        }
    }

    @Test("it is sent without a dose, and the dose of the plan is done meanwhile")
    @MainActor
    func sentWithout() async throws {
        let world = try World(), heard = Heard(), morning = Self.at(10, 8)
        defer { heard.stop() }
        world.server.state.withLock { $0.freeSlot = .slot(morning) }
        await world.enter(planned: morning)
        #expect(world.ledger.read().map(\.slotAt) == [morning])
        #expect(heard.lines == ["done [\(morning.timeIntervalSince1970)]"])
        #expect(await world.repo.takesWithoutSlot().isEmpty)
        await world.pass()
        let sent = try #require(world.server.state.withLock { $0.bodies.first.map { String(bytes: $0, encoding: .utf8) ?? "" } })
        #expect(!sent.contains("scheduledFor") && !sent.contains("forceSlotInstant") && !sent.contains("lannedSlot"))
        #expect(world.ledger.read().map(\.slotAt) == [morning])
        #expect(world.ledger.read().allSatisfy { !$0.isAwaitingUpload })
        #expect(heard.lines.count == 1, "nothing opens in between")
    }

    @Test("the server puts it on another dose: that one is done, the one of the plan open again")
    @MainActor
    func serverKnowsBetter() async throws {
        let world = try World(), heard = Heard(), morning = Self.at(10, 8), other = Self.at(10, 8, 30)
        defer { heard.stop() }
        world.server.state.withLock { $0.freeSlot = .slot(other) }
        await world.enter(planned: morning)
        await world.pass()
        #expect(world.ledger.read().map(\.slotAt) == [other])
        #expect(heard.lines.dropFirst() == ["open [\(morning.timeIntervalSince1970)]", "done [\(other.timeIntervalSince1970)]"])
    }

    @Test("the server puts it on no dose: the one of the plan is open again")
    @MainActor
    func serverNamesNone() async throws {
        let world = try World(), heard = Heard(), morning = Self.at(10, 8)
        defer { heard.stop() }
        world.server.state.withLock { $0.freeSlot = .noSlot }
        await world.enter(planned: morning)
        await world.pass()
        #expect(world.ledger.read().isEmpty)
        #expect(heard.lines.last == "open [\(morning.timeIntervalSince1970)]")
    }

    @Test("in doubt no dose is done, and the queue knows the take until it is sent", arguments: [false, true])
    @MainActor
    func inDoubt(isExtra: Bool) async throws {
        let world = try World(), heard = Heard()
        defer { heard.stop() }
        await world.enter(planned: nil, extra: isExtra)
        #expect(world.ledger.read().isEmpty && heard.lines.isEmpty)
        #expect(await world.repo.takesWithoutSlot() == [.init(medicationId: "med-1", takenAt: Self.at(10, 8, 5), isExtra: isExtra)])
        await world.pass()
        #expect(await world.repo.takesWithoutSlot().isEmpty)
    }

    @Test("the dose of the plan is found for an undo, and only that one")
    func undone() async throws {
        let world = try World(), morning = Self.at(10, 8)
        await world.enter(planned: morning)
        let row = { (id: String, slot: Date) in MedicationIntake(id: "r", medicationId: id, scheduledAt: slot, status: .taken) }
        #expect(await world.repo.waitingMark(of: row("med-1", Self.at(10, 20))) == nil)
        #expect(await world.repo.waitingMark(of: row("med-2", morning)) == nil)
        let mark = try #require(await world.repo.waitingMark(of: row("med-1", morning)))
        #expect(mark.slotAt == morning)
        #expect(try await world.repo.takeBack(mark) == .neverSent)
        #expect(await world.outbox.snapshot.isEmpty)
    }
}
