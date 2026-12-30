import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import SwiftData
import Synchronization
import Testing

/// **"Taken" timed out and "Undo" followed: the dose is open on the server.**
///
/// The take waited in the outbox while the server already had it. The undo
/// only looked at the queue, so the dose stayed taken, or went out once more.
@Suite("Outbox: undo of a take without an answer")
struct UnansweredIntakeUndoTests {
    private static let med = "med-1"
    /// A dose due an hour ago.
    private static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)

    /// A second world over the same store and server is the app after a
    /// restart.
    private struct World {
        let server: IntakeServer
        let container: ModelContainer
        let outbox: OutboxQueue
        let repo: MedicationsRepository

        init(server: IntakeServer = IntakeServer(), container: ModelContainer? = nil) async throws {
            self.server = server
            self.container = try container ?? OutboxStore.makeInMemory()
            outbox = OutboxQueue(testContainer: self.container, currentOwnerProvider: { "user-1" })
            repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ResolvedDoseLedger(url: nil))
            let suite = "unanswered-intake-undo"
            MedicationCapabilities.record([.undoPrecondition, .bulkAlreadyTaken], defaults: UserDefaults(suiteName: suite))
            await repo.useCapabilitySuite(suite)
        }

        /// A pass after `later` seconds.
        func pass(after later: TimeInterval = 0) async {
            let service = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: repo,
                currentUserProvider: { "user-1" },
                clock: { .now.addingTimeInterval(later) }
            )
            await service.runOnce()
        }

        /// Marks the dose the way `route` does. Returns the mark when it got
        /// no answer.
        func mark(_ route: Route, takenAt: Date) async -> UnansweredIntake? {
            let key = IdempotencyKey()
            var mark = UnansweredIntake(medicationId: med, writeKey: key.raw, slotAt: slot, takenAt: takenAt)
            do {
                switch route {
                case .row:
                    mark.rowId = "row-1"
                    mark.keyIsOnRow = false
                    _ = try await repo.record(
                        intake: "row-1", status: .taken, takenAt: takenAt, dose: .init(medicationId: med, slotAt: slot), idempotencyKey: key
                    )
                case .slot:
                    _ = try await repo.recordFromReminderReturningReceipt(
                        medicationId: med, scheduledFor: slot, status: .taken, takenAt: takenAt, idempotencyKey: key
                    )
                case .skipBySlot:
                    mark.takenAt = nil
                    mark.skipped = true
                    _ = try await repo.recordFromReminderReturningReceipt(
                        medicationId: med, scheduledFor: slot, status: .skipped, idempotencyKey: key
                    )
                case .free:
                    mark.slotAt = nil
                    _ = try await repo.logIntakeReturningSlot(
                        medicationId: med, scheduledFor: nil, takenAt: takenAt, skipped: false, extraDose: true, idempotencyKey: key
                    )
                }
                return nil
            } catch {
                return mark
            }
        }
    }

    enum Route: CaseIterable {
        /// The card of a dose with a row, and the wrist.
        case row
        /// A dose without a row: the card, the notification, the widget.
        case slot
        case skipBySlot
        /// An extra dose.
        case free
    }

    private static func serverWithOpenRow() -> IntakeServer {
        let server = IntakeServer()
        server.state.withLock { $0.rows = [.init(id: "row-1", slot: slot)] }
        return server
    }

    private static let firstTap = slot.addingTimeInterval(3000)
    private static let secondTap = slot.addingTimeInterval(3010)

    // MARK: - The answer is lost

    @Test("answer lost, then undo: the dose is open on the server and the take never goes out again", arguments: Route.allCases, [
        HLError.network(.timeout), .network(.connectionLost), .server(status: 500, code: nil, message: ""),
        .server(status: 502, code: nil, message: ""), .server(status: 503, code: nil, message: ""), .server(
            status: 504,
            code: nil,
            message: ""
        )
    ])
    func answerLost(route: Route, lost: HLError) async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(answerLost: lost)
        let mark = try #require(await world.mark(route, takenAt: Self.firstTap))
        #expect(world.server.taken.count + world.server.skipped == 1, "the server has it")
        world.server.set()

        #expect(try await world.repo.takeBack(mark) == .queued)
        #expect(await world.outbox.snapshot.map(\.kind) == [.undoUnansweredIntake], "the take itself is out of the queue")
        await world.pass()

        #expect(world.server.taken.isEmpty)
        #expect(world.server.skipped == 0)
        #expect(world.server.posts == 1)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("the same without a connection, across a restart, two days later", arguments: Route.allCases)
    func offlineAndRestart(route: Route) async throws {
        let before = try await World(server: Self.serverWithOpenRow())
        before.server.set(answerLost: .network(.timeout))
        let mark = try #require(await before.mark(route, takenAt: Self.firstTap))
        before.server.set(down: .offline)
        #expect(try await before.repo.takeBack(mark) == .queued)
        await before.pass()
        #expect(await before.outbox.snapshot.count == 1, "the undo waits for the connection")

        let after = try await World(server: before.server, container: before.container)
        after.server.set()
        await after.pass(after: 2 * 24 * 3600)
        #expect(after.server.taken.isEmpty)
        #expect(after.server.skipped == 0)
        #expect(after.server.posts == 1, "no intake is written, at any age")
        #expect(await after.outbox.snapshot.isEmpty)
    }

    @Test("the app ended between the two steps of the undo: the take is not sent again", arguments: Route.allCases)
    func crashBetweenTheSteps(route: Route) async throws {
        let before = try await World(server: Self.serverWithOpenRow())
        before.server.set(answerLost: .network(.timeout))
        let mark = try #require(await before.mark(route, takenAt: Self.firstTap))
        before.server.set()
        try await before.outbox.enqueue(.init(kind: .undoUnansweredIntake, payload: JSONEncoder.hlDefault.encode(mark)))

        let after = try await World(server: before.server, container: before.container)
        #expect(await after.outbox.snapshot.count == 2)
        await after.pass()
        #expect(after.server.taken.isEmpty)
        #expect(after.server.posts == 1)
        #expect(await after.outbox.snapshot.isEmpty)
    }

    @Test("a replay cut off on the wire counts as sent, also after a restart")
    func cutOffReplay() async throws {
        let before = try await World(server: Self.serverWithOpenRow())
        before.server.set(down: .offline)
        let mark = try #require(await before.mark(.row, takenAt: Self.firstTap))
        before.server.set(answerLost: .canceled)
        await before.pass()
        #expect(before.server.taken.count == 1)

        let after = try await World(server: before.server, container: before.container)
        after.server.set()
        #expect(try await after.repo.takeBack(mark) == .queued)
        await after.pass()
        #expect(after.server.taken.isEmpty)
    }

    // MARK: - Never sent, or not landed

    @Test("never sent: the undo only empties the queue", arguments: Route.allCases)
    func neverSent(route: Route) async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(down: .offline)
        let mark = try #require(await world.mark(route, takenAt: Self.firstTap))
        await world.pass()
        #expect(try await world.repo.takeBack(mark) == .neverSent)
        #expect(await world.outbox.snapshot.isEmpty)
        world.server.set()
        await world.pass(after: 3600)
        #expect(world.server.state.withLock { $0.requests }.isEmpty)
    }

    @Test("sent but not landed: the undo asks again once the server must be through, then it is done")
    func notLanded() async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(down: .network(.timeout))
        let mark = try #require(await world.mark(.row, takenAt: Self.firstTap))
        world.server.set()
        #expect(try await world.repo.takeBack(mark) == .queued)
        await world.pass()
        #expect(await world.outbox.snapshot.count == 1, "the server may still be writing")
        // It was: the take lands late.
        world.server.change("row-1") { $0.takenAt = Self.firstTap }
        await world.pass(after: 120)
        #expect(world.server.taken.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("sent and never landed: nothing is deleted and nothing written")
    func neverLanded() async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(down: .server(status: 503, code: nil, message: ""))
        let mark = try #require(await world.mark(.slot, takenAt: Self.firstTap))
        world.server.set()
        #expect(try await world.repo.takeBack(mark) == .queued)
        await world.pass(after: 300)
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(world.server.posts == 0)
        #expect(world.server.state.withLock { $0.rows.count { !$0.isDeleted } } == 1)
    }

    // MARK: - Back and forth, other devices

    @Test("taken, undone, taken again: the second take stands", arguments: [false, true])
    func takenAgain(offline: Bool) async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(answerLost: .network(.timeout))
        let first = try #require(await world.mark(.row, takenAt: Self.firstTap))
        world.server.set(down: offline ? .offline : nil)
        _ = try await world.repo.takeBack(first)
        #expect(await world.repo.undoWaits(medicationId: Self.med, slotAt: Self.slot, rowId: "row-1"))
        #expect(await world.mark(.slot, takenAt: Self.secondTap) != nil, "lines up behind the undo")
        world.server.set()
        await world.pass()
        #expect(world.server.taken == [Self.secondTap])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("after a restart the queue still names the doses whose delete waits, and none once it is sent")
    func waitingDeletesAreRead() async throws {
        let first = try await World(server: Self.serverWithOpenRow())
        first.server.set(answerLost: .network(.timeout))
        let mark = try #require(await first.mark(.row, takenAt: Self.firstTap))
        #expect(await first.outbox.dosesOfWaitingDeletes().isEmpty, "a take that waits is none")
        first.server.set(down: .offline)
        _ = try await first.repo.takeBack(mark)
        let other = Self.slot.addingTimeInterval(-24 * 3600)
        let proof = try #require(IntakeUndoPrecondition(syncVersion: 1, idempotencyKey: nil))
        await #expect(throws: (any Error).self) {
            try await first.repo.deleteIntake(medicationId: "med-2", eventId: "row-9", proof: .ownWrite(proof), slotAt: other)
        }

        let restarted = try await World(server: first.server, container: first.container)
        let waiting = await restarted.repo.dosesOfWaitingDeletes()
        #expect(Set(waiting.map(\.medicationId)) == [Self.med, "med-2"])
        #expect(waiting.first { $0.medicationId == Self.med }?.slotAt == Self.slot)
        #expect(waiting.first { $0.medicationId == "med-2" }?.slotAt == other)

        restarted.server.set()
        await restarted.pass(after: 600)
        #expect(await restarted.repo.dosesOfWaitingDeletes().allSatisfy { $0.medicationId != Self.med })
    }

    @Test("taken, undone, taken, undone: the dose is open", arguments: [Route.row, .slot])
    func undoneTwice(route: Route) async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(answerLost: .network(.timeout))
        let first = try #require(await world.mark(route, takenAt: Self.firstTap))
        world.server.set(down: .offline)
        _ = try await world.repo.takeBack(first)
        let second = try #require(await world.mark(.slot, takenAt: Self.secondTap))
        #expect(try await world.repo.takeBack(second) == .neverSent)
        world.server.set()
        await world.pass()
        #expect(world.server.taken.isEmpty)
        #expect(world.server.posts == 1)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a take another device wrote since stays", arguments: [Route.row, .slot])
    func otherDevice(route: Route) async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(down: .network(.timeout))
        let mark = try #require(await world.mark(route, takenAt: Self.firstTap))
        world.server.set()
        world.server.change("row-1") { $0.takenAt = Self.secondTap
            $0.key = "pill-box"
        }
        _ = try await world.repo.takeBack(mark)
        await world.pass(after: 300)
        #expect(world.server.taken == [Self.secondTap])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a take another device changed after ours landed stays")
    func changedByOtherDevice() async throws {
        let world = try await World(server: Self.serverWithOpenRow())
        world.server.set(answerLost: .network(.timeout))
        let mark = try #require(await world.mark(.row, takenAt: Self.firstTap))
        world.server.set()
        world.server.change("row-1") { $0.takenAt = Self.secondTap }
        _ = try await world.repo.takeBack(mark)
        await world.pass(after: 300)
        #expect(world.server.taken == [Self.secondTap])
    }
}
