import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Synchronization
import Testing

/// **Server 1.51.0: a skip replaces only the take it names**, a repeated key
/// gets the first answer, and a key of another medication's dose is refused.
@Suite("A deliberate skip names the take the person saw")
struct SeenTakeTests {
    private static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)
    private static let takenAt = slot.addingTimeInterval(300)
    private static let foreign = slot.addingTimeInterval(1500)
    private static let tapped = slot.addingTimeInterval(2400)

    /// The card and the wrist write by status, the history edits the entry.
    enum Route: CaseIterable { case status, edit }

    private struct World {
        let server = IntakeServer()
        let outbox: OutboxQueue
        let repo: MedicationsRepository
        let replay: OutboxReplayService
        let told = Told()

        final class Told: Sendable {
            let already = Mutex<[Date?]>([])
            let discards = Mutex<[OutboxDiscardNotice]>([])
        }

        init(taken: Bool = true, is151: Bool = true) throws {
            server.state.withLock {
                $0.is151 = is151
                $0.rows = [.init(id: "row-1", slot: slot, takenAt: taken ? takenAt : nil, version: 4, via: taken ? "WEB" : nil)]
            }
            let suite = "tests.seen-take.\(is151)"
            let old: Set<MedicationCapability> = [.undoPrecondition, .bulkAlreadyTaken]
            MedicationCapabilities.record(
                is151 ? old.union([.statusAlreadyTaken, .editPrecondition]) : old, defaults: UserDefaults(suiteName: suite)
            )
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
            repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ResolvedDoseLedger(url: nil), capabilitySuite: suite)
            replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: repo,
                currentUserProvider: { "user-1" },
                clock: { .now.addingTimeInterval(600) },
                onDiscarded: { [told] notices in told.discards.withLock { $0 += notices } }
            )
            replay.setAlreadyTakenNotifier { [told] already in told.already.withLock { $0.append(already.takenAt) } }
        }

        func skip(_ route: Route, seen: SeenIntake?) async throws {
            switch route {
            case .status:
                _ = try await repo.record(
                    intake: "row-1", status: .skipped, takenAt: tapped, replacesTake: true, seen: seen,
                    dose: .init(medicationId: "med-1", slotAt: slot)
                )
            case .edit:
                _ = try await repo.updateIntake(
                    medicationId: "med-1", eventId: "row-1", patch: .init(status: "skipped", skipped: true, takenAtField: .null),
                    replacesTake: true, slotAt: slot, seen: seen
                )
            }
        }

        var sent: [[String: Any]] {
            server.state.withLock(\.bodies).compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }

    private static func seen(_ version: Int?) -> SeenIntake {
        SeenIntake(takenAt: takenAt, skipped: false, syncVersion: version)
    }

    @Test("the take the person saw is skipped, online and from the queue", arguments: Route.allCases, [4, nil] as [Int?])
    func replaces(route: Route, version: Int?) async throws {
        for isOnline in [true, false] {
            let world = try World()
            if isOnline {
                try await world.skip(route, seen: Self.seen(version))
            } else {
                world.server.set(down: .offline)
                await #expect(throws: HLError.self) { try await world.skip(route, seen: Self.seen(version)) }
                world.server.set()
                await world.replay.runOnce()
            }
            #expect(world.server.skipped == 1)
            #expect(world.sent.last?["expectedSyncVersion"] as? Int == 4)
            #expect(world.sent.last?["seen"] == nil, "outbox only")
            #expect(await world.outbox.snapshot.isEmpty)
        }
    }

    @Test("someone else's take on the row stays and is named", arguments: Route.allCases, [4, nil] as [Int?])
    func changedSince(route: Route, version: Int?) async throws {
        for isOnline in [true, false] {
            let world = try World()
            if !isOnline {
                world.server.set(down: .offline)
                await #expect(throws: HLError.self) { try await world.skip(route, seen: Self.seen(version)) }
            }
            world.server.change("row-1") { $0.takenAt = Self.foreign }
            world.server.set()
            if isOnline {
                await #expect(throws: MedicationAlreadyTaken.self) { try await world.skip(route, seen: Self.seen(version)) }
            } else {
                await world.replay.runOnce()
                let named = world.told.already.withLock { $0.compactMap(\.self) }
                #expect(named.count == 1 && abs(named[0].timeIntervalSince(Self.foreign)) < 1, "the person hears of it")
            }
            #expect(world.server.taken == [Self.foreign])
            #expect(await world.outbox.snapshot.isEmpty)
            #expect(await world.outbox.deadLetterCount == 0)
        }
    }

    @Test("taken and then skipped without a connection: the last word counts", arguments: Route.allCases)
    func takeStillWaited(route: Route) async throws {
        let world = try World(taken: false)
        world.server.set(down: .offline)
        _ = try? await world.repo.record(
            intake: "row-1", status: .taken, takenAt: Self.takenAt, dose: .init(medicationId: "med-1", slotAt: Self.slot)
        )
        await #expect(throws: HLError.self) { try await world.skip(route, seen: Self.seen(nil)) }
        world.server.set()
        await world.replay.runOnce()
        await world.replay.runOnce()
        #expect(world.server.skipped == 1)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("without the capabilities no version is sent, and the skip goes through as before", arguments: Route.allCases)
    func olderServer(route: Route) async throws {
        let world = try World(is151: false)
        try await world.skip(route, seen: Self.seen(4))
        #expect(world.sent.allSatisfy { $0["expectedSyncVersion"] == nil })
        #expect(world.server.skipped == 1)
    }

    @Test("an edit repeated after the server forgot its key finds its own skip and is done")
    func repeatedLate() async throws {
        let world = try World()
        world.server.set(answerLost: .network(.timeout))
        await #expect(throws: HLError.self) { try await world.skip(.edit, seen: Self.seen(4)) }
        #expect(world.server.skipped == 1)
        world.server.set()
        world.server.state.withLock { $0.firstAnswers = [:] }
        await world.replay.runOnce()
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
        #expect(world.told.already.withLock(\.isEmpty) && world.told.discards.withLock(\.isEmpty))
    }

    // MARK: - The time of the tap

    @Test("a skip on its row says when it was tapped, also days later from the queue")
    func tapTime() async throws {
        let world = try World(taken: false)
        world.server.set(down: .offline)
        _ = try? await world.repo.record(
            intake: "row-1", status: .skipped, takenAt: Self.tapped, dose: .init(medicationId: "med-1", slotAt: Self.slot)
        )
        world.server.set()
        await world.replay.runOnce()
        let sent = try #require(world.sent.last?["takenAt"] as? String)
        let instant = try #require(ISO8601DateFormatter().date(from: sent))
        #expect(abs(instant.timeIntervalSince(Self.tapped)) < 1)
        #expect(world.server.row?.takenAt == nil && world.server.skipped == 1)
    }

    /// The bulk route writes `takenAt` onto the skipped row on every server
    /// so far, so it never gets one with a skip.
    @Test("a skip written by its slot carries no time")
    func bulkSkip() async throws {
        let world = try World(taken: false)
        _ = try await world.repo.recordFromReminder(medicationId: "med-1", scheduledFor: Self.slot, status: .skipped, takenAt: Self.tapped)
        let entry = try #require((world.sent.last?["entries"] as? [[String: Any]])?.first)
        #expect(entry["takenAt"] == nil && entry["skipped"] as? Bool == true)
    }

    // MARK: - Keys

    @Test("a key of another medication's dose is final, and never silent", arguments: [true, false])
    func keyReused(bySlot: Bool) async throws {
        let world = try World(taken: false)
        world.server.state.withLock { $0.knowsKeysElsewhere = true }
        func take() async throws {
            if bySlot {
                _ = try await world.repo.recordFromReminder(
                    medicationId: "med-1",
                    scheduledFor: Self.slot,
                    status: .taken,
                    takenAt: Self.takenAt
                )
            } else {
                _ = try await world.repo.record(
                    intake: "row-1", status: .taken, takenAt: Self.takenAt, dose: .init(medicationId: "med-1", slotAt: Self.slot)
                )
            }
        }
        do {
            try await take()
            Issue.record("refused, so it has to throw")
        } catch let error as HLError {
            guard case .server(422, HLError.intakeKeyReusedCode, _) = error else {
                Issue.record("\(error)")
                return
            }
            #expect(!error.shouldPersistToOutbox)
        }
        #expect(await world.outbox.snapshot.isEmpty)

        world.server.set(down: .offline)
        try? await take()
        world.server.set()
        await world.replay.runOnce()
        #expect(await world.outbox.snapshot.isEmpty, "not sent again by itself")
        #expect(await world.outbox.deadLetterCount == 1, "kept and counted")
        #expect(world.told.discards.withLock { $0.map(\.reason) } == [.serverRejected])
        #expect(await world.replay.hasSettledDoses, "today is read again: the dose is open")
    }

    /// The first pass read version 5, the row moved on to 6, and the server
    /// keeps that 409 as the answer to the key.
    @Test("an undo refused between read and delete asks again under a new key")
    func undoAfterCachedRefusal() async throws {
        let world = try World(taken: false)
        world.server.set(answerLost: .network(.timeout))
        let key = IdempotencyKey()
        _ = try? await world.repo.record(
            intake: "row-1", status: .taken, takenAt: Self.takenAt, dose: .init(medicationId: "med-1", slotAt: Self.slot),
            idempotencyKey: key
        )
        world.server.set()
        let mark = UnansweredIntake(medicationId: "med-1", writeKey: key.raw, rowId: "row-1", slotAt: Self.slot, takenAt: Self.takenAt)
        #expect(try await world.repo.undo(mark) == .queued)
        world.server.state.withLock { $0.changesAfterNextList = true }
        await world.replay.runOnce()
        #expect(!world.server.taken.isEmpty, "refused")
        await world.replay.runOnce()
        #expect(world.server.taken.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty)
    }
}
