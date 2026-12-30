import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import SwiftData
import Testing

/// **An undo puts a dose back to exactly what it was.** A take set to
/// "skipped" and back was written as a new take, at the moment of the undo.
@Suite("Outbox: a row put back to what it was")
struct IntakeRestoreTests {
    private static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 7200)
    /// Three hours early, to the millisecond, from the web.
    private static let takenAt = slot.addingTimeInterval(-3 * 3600 + 0.123)

    private struct World {
        let server: IntakeServer
        let container: ModelContainer
        let outbox: OutboxQueue
        let repo: MedicationsRepository

        static let suite: String = {
            let name = "tests.intake-restore.151"
            MedicationCapabilities.record(
                [.undoPrecondition, .statusAlreadyTaken, .editPrecondition, .bulkAlreadyTaken], defaults: UserDefaults(suiteName: name)
            )
            return name
        }()

        init(server: IntakeServer, container: ModelContainer? = nil) throws {
            self.server = server
            server.state.withLock { $0.is151 = true }
            self.container = try container ?? OutboxStore.makeInMemory()
            outbox = OutboxQueue(testContainer: self.container, currentOwnerProvider: { "user-1" })
            repo = MedicationsRepository(
                api: server,
                outbox: outbox,
                ownDoseLedger: ResolvedDoseLedger(url: nil),
                capabilitySuite: Self.suite
            )
        }

        func pass(after later: TimeInterval = 0) async {
            await OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: repo,
                currentUserProvider: { "user-1" },
                clock: { .now.addingTimeInterval(later) }
            ).runOnce()
        }

        func mark(_ status: IntakeStatus, site: InjectionSite? = nil, snoozedUntil: Date? = nil) async throws {
            _ = try await repo.record(
                intake: "row-1", status: status, injectionSite: site, replacesTake: true,
                seen: SeenIntake(takenAt: IntakeRestoreTests.takenAt, skipped: false, syncVersion: nil),
                dose: .init(medicationId: "med-1", slotAt: slot),
                snoozedUntil: snoozedUntil
            )
        }

        /// The undo of the last mark. `answered`: the app has the version its
        /// own write made, else it reads first.
        func restore(_ row: MedicationIntake, clearsSite: Bool = false, answered: Bool = true) async throws {
            let own = try #require(server.row)
            var mark = UnansweredIntake(
                medicationId: "med-1", writeKey: own.key ?? "none", rowId: "row-1", slotAt: slot, takenAt: own.takenAt, skipped: own.skipped
            )
            if answered { mark = mark.answered("row-1", own.version) }
            mark.before = .init(row, clearsSite: clearsSite)
            _ = try await repo.undo(mark)
        }
    }

    private static func server(taken: Bool) -> IntakeServer {
        let server = IntakeServer()
        server.state.withLock {
            $0.rows = [.init(
                id: "row-1", slot: slot, takenAt: taken ? takenAt : nil, skipped: !taken,
                amount: taken ? "half" : nil, site: taken ? "THIGH_LEFT" : nil, via: taken ? "WEB" : nil
            )]
        }
        return server
    }

    private static func row(_ status: IntakeStatus) -> MedicationIntake {
        MedicationIntake(
            id: "row-1", medicationId: "med-1", scheduledAt: slot, takenAt: status == .taken ? takenAt : nil, status: status
        )
    }

    private func expectTheTake(_ world: World) throws {
        let row = try #require(world.server.row)
        #expect(row.id == "row-1", "still the same row")
        #expect(row.slot == Self.slot, "still on its slot, though it was taken early")
        #expect(try abs(#require(row.takenAt).timeIntervalSince(Self.takenAt)) < 0.001, "the time of the take, not of the undo")
        #expect(!row.skipped)
        #expect(row.amount == "half")
        #expect(row.site == "THIGH_LEFT")
        #expect(row.via == "WEB", "still the web's take")
    }

    @Test("a take set to skipped and back is the same take", arguments: [true, false])
    func takeSkippedAndBack(answered: Bool) async throws {
        let world = try World(server: Self.server(taken: true))
        try await world.mark(.skipped)
        #expect(world.server.skipped == 1)
        try await world.restore(Self.row(.taken), answered: answered)
        await world.pass()
        try expectTheTake(world)
    }

    @Test("what another device wrote since the skip stays, and the undo says so", arguments: [true, false])
    func changedSince(answered: Bool) async throws {
        let world = try World(server: Self.server(taken: true))
        try await world.mark(.skipped)
        let own = try #require(world.server.row)
        var mark = try UnansweredIntake(
            medicationId: "med-1", writeKey: #require(own.key), rowId: "row-1", slotAt: Self.slot, skipped: true
        )
        if answered { mark = mark.answered("row-1", own.version) }
        mark.before = .init(Self.row(.taken), clearsSite: false)
        world.server.change("row-1") { $0.takenAt = Self.slot
            $0.skipped = false
            $0.key = "telegram"
        }
        if answered {
            await #expect(throws: HLError.self) { _ = try await world.repo.undo(mark) }
        } else {
            _ = try await world.repo.undo(mark)
            await world.pass(after: 600)
        }
        #expect(world.server.taken == [Self.slot])
        #expect(world.server.row?.key == "telegram")
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("the same without a connection and across a restart")
    func offlineAndRestart() async throws {
        let before = try World(server: Self.server(taken: true))
        try await before.mark(.skipped)
        before.server.set(down: .offline)
        await #expect(throws: HLError.self) { try await before.restore(Self.row(.taken)) }
        let after = try World(server: before.server, container: before.container)
        after.server.set()
        await after.pass()
        try expectTheTake(after)
        #expect(await after.outbox.snapshot.isEmpty)
    }

    @Test("a skip set to taken and back is the skip, without the site the take brought")
    func skipTakenAndBack() async throws {
        let world = try World(server: Self.server(taken: false))
        try await world.mark(.taken, site: .thighLeft)
        #expect(world.server.row?.site != nil)
        try await world.restore(Self.row(.skipped), clearsSite: true)
        let row = try #require(world.server.row)
        #expect(row.id == "row-1" && row.slot == Self.slot)
        #expect(row.skipped && row.takenAt == nil && row.site == nil)
    }

    @Test("a snoozed dose set to taken and back is open, with the end the snooze had", arguments: [true, false])
    func snoozedTakenAndBack(answered: Bool) async throws {
        let world = try World(server: Self.server(taken: false))
        world.server.change("row-1") { $0.skipped = false }
        let until = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 600).rounded())
        try await world.mark(.snoozed, snoozedUntil: until)
        try await world.mark(.taken)
        #expect(world.server.state.withLock { $0.snoozedUntil } == nil, "a take ends the snooze")
        let before = MedicationIntake(id: "row-1", medicationId: "med-1", scheduledAt: Self.slot, status: .snoozed, snoozedUntil: until)
        try await world.restore(before, answered: answered)
        await world.pass()
        #expect(world.server.taken.isEmpty && world.server.skipped == 0)
        #expect(world.server.row?.id == "row-1")
        #expect(world.server.state.withLock { $0.snoozedUntil } == until)
    }

    @Test("a mark tapped while the row is still being put back goes out after it")
    func laterMarkWaits() async throws {
        let world = try World(server: Self.server(taken: true))
        try await world.mark(.skipped)
        world.server.set(down: .network(.timeout))
        await #expect(throws: HLError.self) { try await world.restore(Self.row(.taken)) }
        world.server.set()
        await #expect(throws: HLError.self) { try await world.mark(.skipped) }
        #expect(await world.outbox.snapshot.map(\.kind) == [.updateIntake, .takeMedication])
        await world.pass()
        #expect(world.server.skipped == 1, "the last tap stands")
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("an ordinary edit names no slot")
    func ordinaryEdit() throws {
        let edit = MedicationsRepository.IntakePatch(takenAtField: .value(Self.takenAt))
        let json = try JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(edit)) as? [String: Any]
        #expect(json?.keys.sorted() == ["takenAt"])
    }
}
