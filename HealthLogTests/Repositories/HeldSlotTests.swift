import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif
import Testing

/// **A take of a dose ahead goes out as a pin, and a pin is refused where the
/// dose has an answer.** Whatever went well by `scheduledFor` still does: no
/// take is lost, and none is reported as failed.
@Suite("A take pinned onto an answered dose", .serialized)
struct HeldSlotTests {
    /// With a fraction that rounds up to the next second.
    private static let now = Date(timeIntervalSince1970: 1_797_580_800.9996)
    private static let soon = Date(timeIntervalSince1970: 1_797_582_600)
    private static let later = Date(timeIntervalSince1970: 1_797_591_600)

    enum Route: CaseIterable, Sendable { case bulk, single }

    private struct World {
        let server = IntakeServer()
        let container = try? OutboxStore.makeInMemory()
        let ledger = ResolvedDoseLedger(url: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))

        /// A queue of its own each time, as after a restart.
        func outbox() throws -> OutboxQueue {
            try OutboxQueue(testContainer: #require(container), currentOwnerProvider: { "user-1" })
        }

        func take(_ slot: Date, by route: Route, amount: String? = nil) async throws {
            let repo = try MedicationsRepository(
                api: server,
                outbox: outbox(),
                ownDoseLedger: ledger,
                capabilitySuite: MedicationsRepository.checksDeletes
            )
            switch route {
            case .bulk:
                try await repo.recordFromReminder(
                    medicationId: "med-1", scheduledFor: slot, status: .taken, takenAt: now, doseTaken: amount
                )
            case .single:
                _ = try await repo.logIntakeReturningSlot(
                    medicationId: "med-1", scheduledFor: slot, takenAt: now, skipped: false, doseTaken: amount
                )
            }
        }

        func pass() async throws {
            let outbox = try outbox()
            await OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                moodRepo: MoodRepository(api: server, outbox: outbox),
                medicationsRepo: MedicationsRepository(
                    api: server,
                    outbox: outbox,
                    ownDoseLedger: ledger,
                    capabilitySuite: MedicationsRepository.checksDeletes
                ),
                currentUserProvider: { "user-1" }
            ).runOnce()
        }

        func waiting() async throws -> Int {
            try await outbox().snapshot.count
        }

        func answer(_ slot: Date, takenAt: Date? = nil, via: String? = nil) {
            server.state.withLock {
                $0.rows.append(.init(id: "other", slot: slot, takenAt: takenAt, skipped: takenAt == nil, key: "their-key", via: via))
            }
        }

        /// The `takenAt` of every write, as it stood on the wire.
        var takenTexts: [String] {
            server.state.withLock { $0.bodies }.compactMap {
                let body = (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
                return ((body?["entries"] as? [[String: Any]])?.first ?? body)?["takenAt"] as? String
            }
        }
    }

    @Test("sent twice, over a restart, the time is the same text and the dose is there once", arguments: Route.allCases)
    func sameText(route: Route) async throws {
        let world = World()
        world.server.set(answerLost: .offline)
        await #expect(throws: HLError.self) { try await world.take(Self.soon, by: route) }
        world.server.set()
        #expect(try await world.waiting() == 1)
        // The kept answer has run out: the pin itself is judged again.
        world.server.state.withLock { $0.bulkAnswers = [:] }
        try await world.pass()
        #expect(world.takenTexts.count == 2)
        #expect(Set(world.takenTexts).count == 1)
        #expect(world.server.taken.count == 1 && world.server.row?.slot == Self.soon)
        #expect(try await world.waiting() == 0)
    }

    @Test("a dose skipped before is taken, at once and from the queue", arguments: Route.allCases, [false, true])
    func overASkip(route: Route, isQueued: Bool) async throws {
        for slot in [Self.soon, Self.later] {
            let world = World()
            if isQueued {
                world.server.set(down: .offline)
                await #expect(throws: HLError.self) { try await world.take(slot, by: route, amount: "10 mg") }
                world.server.set()
            }
            world.answer(slot)
            if isQueued { try await world.pass() } else { try await world.take(slot, by: route, amount: "10 mg") }
            #expect(world.server.taken.count == 1 && world.server.skipped == 0)
            #expect(world.server.row?.slot == slot)
            #expect(world.server.state.withLock { $0.blindDeletes } == 0)
            #expect(try await world.waiting() == 0)
            if route == .single { #expect(world.server.row?.amount == "10 mg") }
        }
    }

    @Test("a take the server recorded itself gives way to the real one", arguments: Route.allCases)
    func overAnAutomaticTake(route: Route) async throws {
        let world = World()
        world.answer(Self.soon, takenAt: Self.soon, via: "AUTO")
        try await world.take(Self.soon, by: route)
        #expect(world.server.taken.count == 1 && world.server.taken.first != Self.soon)
    }

    @Test("a take from elsewhere stands: said with its time, and final in the queue", arguments: Route.allCases)
    func takenElsewhere(route: Route) async throws {
        let theirs = Date(timeIntervalSince1970: 1_797_580_000)
        for slot in [Self.soon, Self.later] {
            let world = World()
            world.answer(slot, takenAt: theirs, via: "WEB")
            await #expect(throws: MedicationAlreadyTaken(takenAt: theirs, source: "WEB")) { try await world.take(slot, by: route) }
            #expect(try await world.waiting() == 0)

            let queued = World()
            queued.server.set(down: .offline)
            await #expect(throws: HLError.self) { try await queued.take(slot, by: route) }
            queued.server.set()
            queued.answer(slot, takenAt: theirs, via: "WEB")
            try await queued.pass()
            #expect(try await queued.waiting() == 0)
            #expect(queued.server.taken == [theirs])
        }
    }

    @Test("landed before and changed since, the later word stands", arguments: Route.allCases, [false, true])
    func changedSince(route: Route, isSkipped: Bool) async throws {
        let world = World(), moved = Date(timeIntervalSince1970: 1_797_580_200)
        world.server.set(answerLost: .offline)
        await #expect(throws: HLError.self) { try await world.take(Self.soon, by: route) }
        world.server.set()
        let id = try #require(world.server.row?.id)
        world.server.change(id) { row in
            row.takenAt = isSkipped ? nil : moved
            row.skipped = isSkipped
        }
        world.server.state.withLock { $0.bulkAnswers = [:] }
        try await world.pass()
        #expect(world.server.row?.id == id)
        #expect(world.server.taken == (isSkipped ? [] : [moved]))
        #expect(try await world.waiting() == 0)
    }

    @Test("broken off after the skip was removed, the take is still sent", arguments: Route.allCases)
    func brokenOff(route: Route) async throws {
        let world = World()
        world.answer(Self.soon)
        world.server.state.withLock { $0.postsLostAfterDelete = 1 }
        await #expect(throws: HLError.self) { try await world.take(Self.soon, by: route) }
        #expect(try await world.waiting() == 1)
        try await world.pass()
        #expect(world.server.taken.count == 1 && world.server.skipped == 0)
        #expect(try await world.waiting() == 0)
    }

    @Test("a skip changed in between is not removed on the chance, and the take waits for the next pass", arguments: Route.allCases)
    func changedInBetween(route: Route) async throws {
        let world = World()
        world.answer(Self.soon)
        world.server.state.withLock { $0.changesAfterNextList = true }
        await #expect(throws: HLError.self) { try await world.take(Self.soon, by: route) }
        #expect(world.server.skipped == 1)
        #expect(try await world.waiting() == 1)
        try await world.pass()
        #expect(world.server.taken.count == 1 && world.server.skipped == 0)
    }

    @Test("the times were changed meanwhile: the server places the take", arguments: Route.allCases)
    func noLongerADose(route: Route) async throws {
        let world = World()
        world.server.state.withLock { $0.plan = [] }
        try await world.take(Self.soon, by: route)
        #expect(world.server.taken.count == 1)
        #expect(try await world.waiting() == 0)
        await #expect(throws: HLError.self) { try await world.take(Self.later, by: route) }
    }

    @Test("the refusal of the single route says who holds the dose; a move in the history keeps its sentence")
    func refusal() {
        let code = IntakeWriteRefusal.forceSlotOccupiedCode
        func thrown(_ path: String, _ meta: String, status: Int = 422) -> (any Error)? {
            let body = Data(#"{"data":null,"error":"x","meta":{"errorCode":"\#(code)"\#(meta)}}"#.utf8)
            do {
                try IntakeWriteRefusal.throwIfPinHeld(path: path, status: status, code: code, body: body)
                return nil
            } catch { return error }
        }
        let post = "/api/medications/m1/intake", taken = #","takenAt":"2026-12-18T07:00:00.000Z","takenVia":"WEB""#
        #expect(thrown(post, taken) as? IntakePinHeld == IntakePinHeld(takenAt: Date(timeIntervalSince1970: 1_797_577_200), source: "WEB"))
        #expect(thrown(post, #","takenAt":null,"takenVia":null"#) as? IntakePinHeld == IntakePinHeld(takenAt: nil, source: nil))
        #expect(thrown(post, "") as? IntakePinHeld == IntakePinHeld(takenAt: nil, source: nil))
        #expect(thrown(post, taken, status: 409) == nil)
        #expect(thrown(post + "/row-1", taken) is HLError)
    }
}
