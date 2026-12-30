import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// **An undo never takes back what someone else recorded.** (review of 1.7.3
/// and 1.8.0) Its DELETE went out without a condition, or with the version and
/// key of the row it had just read, which always match.
@Suite("Undo of an intake: somebody else's take stays")
struct ForeignIntakeUndoTests {
    private static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)
    private static let ownTap = slot.addingTimeInterval(3000)
    private static let foreign = slot.addingTimeInterval(3100)

    enum Version: String, CaseIterable {
        /// Knows no condition at all.
        case v148
        /// Checks deletes; the route by row keeps no key.
        case v150
        case v151

        var suite: String {
            let name = "tests.foreign-intake.\(rawValue)"
            let keys: Set<MedicationCapability> = switch self {
            case .v148: []
            case .v150: [.undoPrecondition, .bulkAlreadyTaken]
            case .v151: [.undoPrecondition, .bulkAlreadyTaken, .statusAlreadyTaken, .editPrecondition]
            }
            MedicationCapabilities.record(keys, defaults: UserDefaults(suiteName: name))
            return name
        }
    }

    private struct World {
        let server = IntakeServer()
        let outbox: OutboxQueue
        let repo: MedicationsRepository
        let version: Version

        init(_ version: Version) throws {
            self.version = version
            server.state.withLock {
                $0.is151 = version == .v151
                $0.rows = [.init(id: "row-1", slot: slot)]
            }
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
            repo = MedicationsRepository(
                api: server, outbox: outbox, ownDoseLedger: ResolvedDoseLedger(url: nil), capabilitySuite: version.suite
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

        /// "Taken" on the row, as the card and the wrist do.
        func take(at instant: Date = ownTap) async -> (mark: UnansweredIntake, error: Error?) {
            let key = IdempotencyKey()
            var mark = UnansweredIntake(
                medicationId: "med-1", writeKey: key.raw, rowId: "row-1", slotAt: slot, takenAt: instant, keyIsOnRow: version == .v151
            )
            do {
                let saved = try await repo.record(
                    intake: "row-1", status: .taken, takenAt: instant, dose: .init(medicationId: "med-1", slotAt: slot), idempotencyKey: key
                )
                mark = mark.answered(saved.id, saved.syncVersion)
                return (mark, nil)
            } catch {
                return (mark, error)
            }
        }

        func takeElsewhere() {
            server.change("row-1") { $0.takenAt = foreign
                $0.skipped = false
                $0.key = "telegram"
                $0.via = "TELEGRAM"
            }
        }

        var blindDeletes: Int {
            server.state.withLock { $0.blindDeletes }
        }
    }

    @Test("the answer was lost, the queue is empty by now, and someone else has taken the dose", arguments: Version.allCases, [true, false])
    func queueAlreadyThrough(version: Version, landed: Bool) async throws {
        let world = try World(version)
        world.server.set(down: landed ? nil : .network(.timeout), answerLost: landed ? .network(.timeout) : nil)
        let (mark, error) = await world.take()
        #expect(error != nil)
        world.server.set()
        await world.pass(after: 120)
        #expect(await world.outbox.snapshot.isEmpty, "the queue is through")
        world.takeElsewhere()

        _ = try await world.repo.undo(mark)
        await world.pass(after: 600)
        #expect(world.server.taken == [Self.foreign])
        #expect(world.blindDeletes == 0)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("our own take is still taken back, on every server", arguments: Version.allCases, [true, false])
    func ownTake(version: Version, lost: Bool) async throws {
        let world = try World(version)
        if lost { world.server.set(answerLost: .network(.timeout)) }
        let (mark, _) = await world.take()
        world.server.set()
        await world.pass(after: 120)
        #expect(world.server.taken == [Self.ownTap])
        _ = try await world.repo.undo(mark)
        await world.pass(after: 600)
        #expect(world.server.taken.isEmpty)
        #expect(world.blindDeletes == (version == .v148 ? 1 : 0), "1.48 knows no condition: read and proven first")
    }

    @Test("an answered take someone else changed since", arguments: Version.allCases)
    func changedSince(version: Version) async throws {
        let world = try World(version)
        let (mark, error) = await world.take()
        #expect(error == nil)
        world.takeElsewhere()
        do {
            _ = try await world.repo.undo(mark)
            #expect(version == .v148, "a server that checks answers 409")
        } catch {
            #expect(IntakeUndoPrecondition.isChangedSinceSeen(error))
        }
        await world.pass()
        #expect(world.server.taken == [Self.foreign])
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("a skip without an answer, and someone else skipped the dose: only the key tells them apart")
    func foreignSkip() async throws {
        let world = try World(.v151)
        let mark = UnansweredIntake(medicationId: "med-1", writeKey: "own", rowId: "row-1", slotAt: Self.slot, skipped: true)
        world.server.change("row-1") { $0.skipped = true
            $0.key = "telegram"
        }
        _ = try await world.repo.undo(mark)
        await world.pass(after: 600)
        #expect(world.server.skipped == 1)
    }

    @Test("the dose was taken elsewhere first: the tap wrote nothing, and nothing can be undone")
    func alreadyTaken() async throws {
        let world = try World(.v151)
        world.takeElsewhere()
        let (mark, error) = await world.take()
        #expect(error is MedicationAlreadyTaken)
        #expect(!mark.isAnswered && mark.syncVersion == nil, "the foreign version is nowhere")
        _ = try await world.repo.undo(mark)
        await world.pass(after: 600)
        #expect(world.server.taken == [Self.foreign])
    }

    // MARK: - Deleted from the history

    @Test("an entry deleted from the history: the one the person saw, or none", arguments: Version.allCases, [true, false])
    func history(version: Version, changed: Bool) async throws {
        let world = try World(version)
        world.server.change("row-1") { $0.takenAt = Self.ownTap }
        // The dose history names no version, the intake list does.
        for syncVersion in [nil, world.server.row?.version] {
            let world = try World(version)
            world.server.change("row-1") { $0.takenAt = Self.ownTap }
            let seen = SeenIntake(takenAt: Self.ownTap, skipped: false, syncVersion: syncVersion)
            if changed { world.takeElsewhere() }
            do {
                try await world.repo.deleteIntake(medicationId: "med-1", eventId: "row-1", proof: .seen(seen))
                #expect(!changed)
            } catch {
                #expect(changed && IntakeUndoPrecondition.isChangedSinceSeen(error))
            }
            #expect(world.server.taken == (changed ? [Self.foreign] : []))
            #expect(world.blindDeletes == (version == .v148 && !changed ? 1 : 0))
        }
    }

    @Test("deleted offline: proven when the connection is back, and left alone when it changed", arguments: Version.allCases, [true, false])
    func historyOffline(version: Version, changed: Bool) async throws {
        let world = try World(version)
        world.server.change("row-1") { $0.takenAt = Self.ownTap }
        world.server.set(down: .offline)
        await #expect(throws: HLError.self) {
            try await world.repo.deleteIntake(
                medicationId: "med-1", eventId: "row-1", proof: .seen(.init(takenAt: Self.ownTap, skipped: false, syncVersion: nil))
            )
        }
        if changed { world.takeElsewhere() }
        world.server.set()
        await world.pass(after: 120)
        #expect(world.server.taken == (changed ? [Self.foreign] : []))
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("update path: a delete an older build queued without a word goes only on a row untouched since", arguments: [true, false])
    func oldQueuedDelete(changed: Bool) async throws {
        let world = try World(.v150)
        world.server.state.withLock {
            $0.rows[0].takenAt = Self.ownTap
            $0.rows[0].updatedAt = .now.addingTimeInterval(-600)
        }
        try await world.outbox.enqueue(.init(
            kind: .deleteIntake, payload: Data(#"{"medicationId":"med-1","eventId":"row-1"}"#.utf8),
            createdAt: .now.addingTimeInterval(-300)
        ))
        if changed { world.takeElsewhere() }
        await world.pass()
        #expect(world.server.taken == (changed ? [Self.foreign] : []))
        #expect(world.blindDeletes == 0)
        #expect(await world.outbox.snapshot.isEmpty)
    }

    @Test("an entry far down the history is found, not taken for gone")
    func farDown() async throws {
        let world = try World(.v148)
        world.server.state.withLock { state in
            state.pageSize = 500
            state.rows = (0 ..< 1200).map { .init(id: "row-\($0)", slot: Self.slot, takenAt: Self.ownTap) }
        }
        try await world.repo.deleteIntake(
            medicationId: "med-1", eventId: "row-1150", proof: .seen(.init(takenAt: Self.ownTap, skipped: false, syncVersion: nil))
        )
        #expect(world.server.state.withLock { $0.rows[1150].isDeleted })
    }
}
