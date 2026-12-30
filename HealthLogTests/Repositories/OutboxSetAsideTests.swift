import Foundation
@testable import HealthLog
import Testing

/// A create set aside because its first send may have landed goes out only when
/// the person says so, and what they wrote on the record meanwhile goes with it.
///
/// Up to 1.7.3 every entry made without a connection ended up there after 23
/// hours. An update must not send these by itself: a delete made on such an entry
/// had been used up on the way (404 on the phone's id, no trace), a correction
/// lay beside it refused.
@Suite("Entries set aside, and what was written on them", .serialized, .isolatedSkipRegister, .mockURLSession)
struct OutboxSetAsideTests {
    enum Entry: CaseIterable, Sendable {
        case reading, mood

        var route: String {
            self == .reading ? "/api/measurements" : "/api/mood-entries"
        }
    }

    private struct World {
        let outbox: OutboxQueue
        let clock: C4Clock
        let discards = C4Discards()
        let server = FakeRecordServer(knowsPhoneIDs: false)
        let replay: OutboxReplayService

        init() throws {
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { WAFixture.owner })
            let clock = C4Clock()
            self.clock = clock
            replay = server.replay(outbox, clock: { clock.now }, discards: discards)
            server.install()
        }

        var marker: String {
            "\(OutboxReplayService.unconfirmedPrefix)\(Int(clock.now.timeIntervalSince1970))"
        }

        /// An entry as 1.7.3 queued it without a connection: noted as possibly
        /// sent. `minute`: how long after the first it was made.
        @discardableResult
        func queue(_ entry: Entry, id: String = "local-1", value: Double = 82, minute: Double = 0) async throws -> UUID {
            let encoder = JSONEncoder.hlDefault
            let instant = Date(timeIntervalSince1970: 1_790_000_000)
            let payload = switch entry {
            case .reading:
                try encoder.encode(HealthLog.Measurement(
                    id: id, kind: .weight, recordedAt: instant, value: .scalar(value), source: .manual
                ))
            case .mood:
                try encoder.encode(MoodEntry(id: id, recordedAt: instant, score: 2))
            }
            let op = OutboxQueue.Operation(
                kind: entry == .reading ? .createMeasurement : .logMood,
                payload: payload,
                createdAt: clock.now.addingTimeInterval(minute * 60),
                clientEntityId: id,
                lastError: marker
            )
            try await outbox.enqueue(op)
            return op.id
        }

        /// The correction 1.7.3 queued behind it.
        func correct(_ entry: Entry) async throws -> UUID {
            let encoder = JSONEncoder.hlDefault
            let payload = switch entry {
            case .reading:
                try encoder.encode(OutboxQueue.Payloads.UpdateMeasurement(
                    id: "local-1", patch: MeasurementPatch(value: 72), kind: .weight
                ))
            case .mood:
                try encoder.encode(OutboxQueue.Payloads.UpdateMood(id: "local-1", patch: MoodEntryPatch(score: 4)))
            }
            let op = OutboxQueue.Operation(
                kind: entry == .reading ? .updateMeasurement : .updateMood,
                payload: payload,
                createdAt: clock.now.addingTimeInterval(60),
                clientEntityId: "local-1"
            )
            try await outbox.enqueue(op)
            return op.id
        }

        func passes(_ count: Int = 2) async {
            for _ in 0 ..< count {
                await replay.runOnce()
            }
        }
    }

    @Test("an entry of 1.7.3 that waited for days stays until the person sends it", arguments: Entry.allCases, [false, true])
    func nothingByItself(entry: Entry, alreadySetAside: Bool) async throws {
        let world = try World()
        let id = try await world.queue(entry)
        if alreadySetAside { try await world.outbox.markDeadLetter(id: id, lastError: world.marker) }
        world.clock.advance(by: 48 * 3600)
        await world.passes(3)
        #expect(world.server.calls.isEmpty, "a delete made on it left no trace: only the person knows")
        #expect(await world.outbox.heldGroups() == [OutboxHeldGroup(reason: .unconfirmedTooLong, count: 1)])

        #expect(try await world.outbox.rearmHeld() == 1)
        await world.passes()
        #expect(world.server.calls == ["POST \(entry.route)"])
        #expect(await world.outbox.heldGroups().isEmpty)
    }

    @Test("a correction 1.7.3 saw refused goes out right behind its entry, never without it", arguments: Entry.allCases)
    func correctionFollows(entry: Entry) async throws {
        let world = try World()
        let create = try await world.queue(entry)
        let edit = try await world.correct(entry)
        try await world.outbox.markDeadLetter(id: create, lastError: world.marker)
        try await world.outbox.markDeadLetter(id: edit, lastError: "404")
        world.clock.advance(by: 48 * 3600)
        await world.passes()
        #expect(world.server.calls.isEmpty)

        _ = try await world.outbox.rearmHeld()
        await world.passes()
        #expect(world.server.calls == ["POST \(entry.route)", "PUT \(entry.route)/srv-1"])
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
        if entry == .reading { #expect(world.server.values == [82, 72]) }
    }

    @Test("a correction that overtook its waiting entry under 1.7.3 comes back in line", arguments: Entry.allCases)
    func correctionOfAWaitingEntry(entry: Entry) async throws {
        let world = try World()
        try await world.queue(entry)
        let edit = try await world.correct(entry)
        try await world.outbox.markDeadLetter(id: edit, lastError: "404")
        world.clock.advance(by: 3600)
        await world.passes()
        #expect(world.server.calls == ["POST \(entry.route)", "PUT \(entry.route)/srv-1"])
        #expect(await world.outbox.deadLetterCount == 0)
    }

    /// The form of 1.7.3 reported an error although the entry was queued, so it
    /// was corrected and sent again: two entries of one instant.
    @Test("of two entries for one instant the later one reaches the server, the other is reported", arguments: Entry.allCases)
    func latestOfTwins(entry: Entry) async throws {
        let world = try World()
        for (index, value) in [82.0, 72].enumerated() {
            let id = try await world.queue(entry, id: "local-\(index)", value: value, minute: Double(index))
            try await world.outbox.markDeadLetter(id: id, lastError: world.marker)
        }
        world.clock.advance(by: 48 * 3600)
        await world.passes()
        #expect(world.server.calls.isEmpty)

        #expect(try await world.outbox.rearmHeld() == 2)
        await world.passes()
        if entry == .reading { #expect(world.server.values == [72]) }
        #expect(world.server.calls.count == 2)
        #expect(world.discards.all.map(\.reason) == [.serverRejected])
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.heldGroups().isEmpty)
    }

    @Test("a later entry that cannot be sent yet keeps the earlier one of its instant back")
    func twinWaits() async throws {
        let world = try World()
        try await world.queue(.reading, id: "local-0", value: 82)
        try await world.queue(.reading, id: "local-1", value: 72, minute: 1)
        MockURLProtocol.install { WAFixture.reply($0, 503) }
        await world.passes(1)
        world.server.install()
        world.clock.advance(by: 60)
        await world.passes(1)
        #expect(world.server.values == [72])
    }

    @Test("a delete of an entry set aside is found and goes with it", arguments: [false, true])
    func deleteOfASetAsideEntry(undone: Bool) async throws {
        let world = try World()
        let id = try await world.queue(.reading)
        try await world.outbox.markDeadLetter(id: id, lastError: world.marker)
        let readings = MeasurementsRepository(api: WAFixture.api(), outbox: world.outbox)
        try await readings.delete(id: "local-1")
        world.clock.advance(by: 3600)
        await world.passes()
        #expect(world.server.calls.isEmpty)
        #expect(await world.outbox.snapshot.isEmpty, "the delete is set aside with its entry, it does not wait alone")

        if undone {
            #expect(await readings.withdrawQueuedDelete(ids: ["local-1"]) == .withdrawn(mayHaveLanded: false))
        }
        _ = try await world.outbox.rearmHeld()
        await world.passes()
        #expect(world.server.calls == ["POST /api/measurements"] + (undone ? [] : ["DELETE /api/measurements/srv-1"]))
        #expect(await world.outbox.deadLetterCount == 0)
    }

    @Test("a dose noted as possibly sent goes out at any age: the server books a slot once")
    func doseIsNeverSetAside() async throws {
        let world = try World()
        try await WAFixture.enqueueIntake(world.outbox)
        let row = try #require(await world.outbox.snapshot.first)
        try await world.outbox.touchAttempt(id: row.id, lastError: world.marker)
        MockURLProtocol.install { WAFixture.reply($0, 201, WAFixture.intakeLogged) }
        world.clock.advance(by: 72 * 3600)
        await world.passes(1)
        #expect(await world.outbox.snapshot.isEmpty)
        #expect(await world.outbox.deadLetterCount == 0)
        #expect(world.discards.all.isEmpty)
    }

    @Test("a change made on an entry that has just landed starts a pass")
    func lateChangeStartsAPass() async throws {
        let world = try World()
        let started = C4Discards()
        world.outbox.setReplayTrigger { started.add([.init(kind: "pass", reason: .unroutable)]) }
        try await world.outbox.applyEntityRemap(from: "optimistic-1", to: "srv-1")
        let allergies = AllergiesRepository(api: WAFixture.api(), outbox: world.outbox)
        await #expect(throws: HLError.offline) {
            _ = try await allergies.update(id: "optimistic-1", AllergyPatch(note: .clear))
        }
        #expect(started.all.count == 1)
        await world.passes(1)
        #expect(world.server.calls == ["PATCH /api/allergies/srv-1"])
    }
}
