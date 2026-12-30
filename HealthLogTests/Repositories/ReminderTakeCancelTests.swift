import Foundation
@testable import HealthLog
import SwiftData
import Testing

// swiftlint:disable force_unwrapping

/// What a person did in the system's time budget is never lost without a word.
///
/// The system cancels an App Intent, a Live Activity or relay intent, a
/// notification action when its time budget runs out. Up to b330 the
/// write-ahead row went with the cancelled send, and the tap was gone. Build
/// 331 kept the row for the bulk take alone: the same tap on the extra-dose
/// route, and a mood, a reading or a custom value logged by intent, were still
/// lost. The calling context decides now (`SystemBudget`), so every write on
/// every route keeps its row there, and goes out on the next replay under the
/// key the first request carried. Inside the app a cancelled write still drops
/// its row, the take included.
@Suite("A write in the system's time budget survives a cancelled send", .serialized, .isolatedSkipRegister, .mockURLSession)
struct ReminderTakeCancelTests {
    private static let slot = Date(timeIntervalSince1970: 1_781_330_400)

    private static let inserted = Data(#"""
    {"data":{"processed":1,"inserted":1,"duplicates":0,"entries":[{"index":0,"status":"inserted","id":"evt-1"}]}}
    """#.utf8)

    private static let alreadyTaken = Data(#"""
    {"data":{"processed":1,"inserted":0,"duplicates":0,"entries":[{"index":0,"status":"skipped",
    "reason":"already_taken","takenAt":"2026-06-13T06:05:00.000Z","takenVia":"IOS"}]}}
    """#.utf8)

    private func take(_ repo: MedicationsRepository) async throws {
        _ = try await repo.recordFromReminderReturningReceipt(
            medicationId: "med-1",
            scheduledFor: Self.slot,
            status: .taken,
            takenAt: Self.slot.addingTimeInterval(300)
        )
    }

    /// Starts a take against a server that never answers and cancels it once
    /// the request is out, the way the system ends an intent out of time.
    private func cancelledTake(on outbox: OutboxQueue) async throws -> (key: String, error: Error?) {
        let stalled = WAStalledAPI()
        let live = Task { try await SystemBudget.run { try await take(MedicationsRepository(api: stalled, outbox: outbox)) } }
        await stalled.requestLeft()
        let key = try #require(stalled.log.all.first?.key)
        live.cancel()
        let outcome = await live.result
        if case let .failure(error) = outcome { return (key, error) }
        return (key, nil)
    }

    // MARK: - The reminder take

    @Test("a take cancelled mid-send keeps its row under its key and reads as queued")
    func cancelledTakeKeepsItsRow() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let (key, error) = try await cancelledTake(on: outbox)

        #expect((error as? HLError) == .network(.writeCancelled), "the caller reports queued, not failed")
        let row = try #require(await outbox.snapshot.first, "the tap is on disk")
        #expect(await outbox.snapshot.count == 1)
        #expect(row.kind == .takeMedication)
        #expect(row.idempotencyKey == key, "the replay must carry the key the first request left with")
        #expect(OutboxReplayService.unconfirmedSince(row.lastError) != nil, "for its undo: the server may have it")
        #expect(await outbox.waitingCount(in: [row]) == 1, "the replay may send it now")
    }

    @Test("the Live Activity keeps its check when the system cancels the take")
    func liveActivityKeepsTheCheck() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let (_, error) = try await cancelledTake(on: outbox)
        #expect(MarkDoseFromLiveActivityIntent.commitOutcome(signedIn: true, error: error) == .recorded)
    }

    @Test("a take cancelled before its request got a token is kept the same way")
    func takeCancelledByTheClientIsKept() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let canceled = WAFailingAPI(error: .canceled)
        await #expect(throws: HLError.network(.writeCancelled)) {
            try await SystemBudget.run { try await take(MedicationsRepository(api: canceled, outbox: outbox)) }
        }
        let key = try #require(canceled.log.all.first?.key)
        #expect(await outbox.snapshot.map(\.idempotencyKey) == [key])
    }

    @Test("the kept take goes out once on the next replay, under its key")
    func keptTakeIsDeliveredOnce() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let (key, _) = try await cancelledTake(on: outbox)

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Self.inserted)
        }
        let replay = WAFixture.replay(outbox: outbox)
        await replay.runOnce()
        await replay.runOnce()

        #expect(wire.all == [WAWireCall(method: "POST", path: "/api/medications/intake/bulk", key: key)])
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    @Test("a cancelled take that had landed is folded by the server: no second dose, nothing dead-lettered")
    func keptTakeThatLandedIsNoDoubleDose() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let (key, _) = try await cancelledTake(on: outbox)

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Self.alreadyTaken)
        }
        let discards = C4Discards()
        let replay = WAFixture.replay(outbox: outbox, discards: discards)
        await replay.runOnce()
        await replay.runOnce()

        #expect(wire.all == [WAWireCall(method: "POST", path: "/api/medications/intake/bulk", key: key)])
        #expect(await outbox.snapshot.isEmpty, "the dose is on the server: nothing left to send")
        #expect(await outbox.deadLetterCount == 0)
        #expect(discards.all.isEmpty, "not a failure")
    }

    @Test("the kept take survives a restart and is delivered by the next process")
    func keptTakeSurvivesARestart() async throws {
        let container = try OutboxStore.makeInMemory()
        let (key, _) = try await cancelledTake(on: WAFixture.queue(on: container))

        let after = WAFixture.queue(on: container)
        let row = try #require(await after.snapshot.first, "the tap outlives the process")
        #expect(row.idempotencyKey == key)

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 200, Self.inserted)
        }
        await WAFixture.replay(outbox: after).runOnce()

        #expect(wire.all == [WAWireCall(method: "POST", path: "/api/medications/intake/bulk", key: key)])
        #expect(await after.snapshot.isEmpty)
    }

    @Test("a refused take still leaves nothing behind")
    func refusedTakeIsRemoved() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        MockURLProtocol.install { req in
            let body = #"{"data":{"processed":1,"inserted":0,"duplicates":0,"entries":[{"index":0,"status":"skipped","reason":"medication_not_found"}]}}"#
            return WAFixture.reply(req, 200, Data(body.utf8))
        }
        await #expect(throws: HLError.self) {
            try await take(MedicationsRepository(api: WAFixture.api(), outbox: outbox))
        }
        #expect(await outbox.snapshot.isEmpty)
    }

    // MARK: - The context decides, not the route

    @Test("the budget is a task-local: off by default, on inside the scope, inherited by a child task, gone after it")
    func budgetScope() async {
        #expect(!SystemBudget.isRunning)
        await SystemBudget.run {
            #expect(SystemBudget.isRunning)
            let inherited = await Task { SystemBudget.isRunning }.value
            #expect(inherited, "a task the entry point starts carries it")
            let detached = await Task.detached { SystemBudget.isRunning }.value
            #expect(!detached)
        }
        #expect(!SystemBudget.isRunning)
    }

    @Test("the same tap on the extra-dose route (a dose more than six hours ahead) keeps its row too")
    func extraDoseRouteKeepsItsRow() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let stalled = WAStalledAPI()
        let repo = MedicationsRepository(api: stalled, outbox: outbox)
        let live = Task {
            try await SystemBudget.run {
                _ = try await repo.recordFromReminderReturningReceipt(
                    medicationId: "med-1",
                    scheduledFor: Self.slot.addingTimeInterval(8 * 3600),
                    status: .taken,
                    takenAt: Self.slot
                )
            }
        }
        await stalled.requestLeft()
        let left = try #require(stalled.log.all.first)
        #expect(left.path == "/api/medications/med-1/intake", "the single route, where an extra dose can be said")
        live.cancel()
        let outcome = await live.result

        #expect(throws: HLError.network(.writeCancelled)) { try outcome.get() }
        let row = try #require(await outbox.snapshot.first, "the tap is on disk")
        #expect(await outbox.snapshot.count == 1)
        #expect(row.kind == .logMedicationIntake)
        #expect(row.idempotencyKey == left.key)
    }

    private static func weight() -> HealthLog.Measurement {
        HealthLog.Measurement(id: "local-tc", kind: .weight, recordedAt: slot, value: .scalar(81.0))
    }

    /// One write an intent makes besides the take.
    private struct IntentWrite {
        let name: String
        let kind: OutboxQueue.Operation.Kind
        let run: @Sendable () async throws -> Void
    }

    /// A reading (also blood pressure and glucose, which go through the same
    /// create), a mood and a custom value.
    private static func intentWrites(api: any APIClientProtocol, outbox: OutboxQueue) -> [IntentWrite] {
        [
            IntentWrite(name: "reading", kind: .createMeasurement) {
                _ = try await MeasurementsRepository(api: api, outbox: outbox).create(weight())
            },
            IntentWrite(name: "mood", kind: .logMood) {
                _ = try await MoodRepository(api: api, outbox: outbox).log(score: 4, tags: [], note: nil)
            },
            IntentWrite(name: "custom value", kind: .createCustomMetricEntry) {
                _ = try await CustomMetricsRepository(api: api, outbox: outbox)
                    .createEntry(
                        metricID: "metric-1",
                        CustomMetricEntryCreate(value: 3, measuredAt: "2026-06-13T06:00:00.000Z"),
                        clientEntityId: "optimistic-test"
                    )
            }
        ]
    }

    @Test("a reading, a mood and a custom value logged by intent keep their row when the system cancels the send")
    func everyIntentWriteKeepsItsRow() async throws {
        for index in 0 ..< 3 {
            let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
            let canceled = WAFailingAPI(error: .canceled)
            let write = Self.intentWrites(api: canceled, outbox: outbox)[index]
            let (name, kind) = (write.name, write.kind)
            await #expect(throws: HLError.network(.writeCancelled), "\(name): the intent reports queued") {
                try await SystemBudget.run { try await write.run() }
            }
            let key = try #require(canceled.log.all.first?.key)
            let row = try #require(await outbox.snapshot.first, "\(name): on disk")
            #expect(await outbox.snapshot.count == 1, "\(name)")
            #expect(row.kind == kind, "\(name)")
            #expect(row.idempotencyKey == key, "\(name): the replay carries the key the first request left with")
            #expect(row.lastError != nil, "\(name): held to the server's key window, so it is never booked twice blind")
        }
    }

    @Test("a kept record the server only knows by its key goes out once on the next replay, under that key")
    func keptRecordIsDeliveredOnce() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let stalled = WAStalledAPI()
        let live = Task {
            try await SystemBudget.run {
                _ = try await AllergiesRepository(api: stalled, outbox: outbox)
                    .create(AllergyCreate(substance: "Penicillin", category: .medication))
            }
        }
        await stalled.requestLeft()
        let left = try #require(stalled.log.all.first)
        live.cancel()
        let outcome = await live.result
        #expect(throws: HLError.network(.writeCancelled)) { try outcome.get() }
        #expect(await outbox.snapshot.map(\.idempotencyKey) == [left.key])

        let wire = WAWireLog()
        MockURLProtocol.install { req in
            wire.record(req)
            return WAFixture.reply(req, 201, WAFixture.allergyCreated)
        }
        let clock = C4Clock()
        let replay = WAFixture.replay(outbox: outbox, clock: clock)
        clock.advance(by: 3600)
        await replay.runOnce()
        await replay.runOnce()

        #expect(wire.all == [WAWireCall(method: "POST", path: "/api/allergies", key: left.key)], "one record, one request, the same key")
        #expect(await outbox.snapshot.isEmpty)
        #expect(await outbox.deadLetterCount == 0)
    }

    @Test("write-ahead itself: in the budget a cancelled send of any kind keeps its row, a refusal still removes it")
    func writeAheadFollowsTheContext() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let op = try OutboxQueue.Operation(
            kind: .createMeasurement,
            payload: JSONEncoder.hlDefault.encode(Self.weight()),
            idempotencyKey: "tc-measurement"
        )
        let cancelled: @Sendable () async throws -> Void = { throw CancellationError() }
        await #expect(throws: HLError.network(.writeCancelled)) {
            try await SystemBudget.run { try await outbox.writeAhead(op, send: cancelled) }
        }
        #expect(await outbox.snapshot.map(\.idempotencyKey) == ["tc-measurement"])

        let refused = try OutboxQueue.Operation(
            kind: .createMeasurement,
            payload: JSONEncoder.hlDefault.encode(Self.weight()),
            idempotencyKey: "tc-refused"
        )
        await #expect(throws: HLError.self) {
            let refuse: @Sendable () async throws -> Void = { throw HLError.server(status: 422, code: "nope", message: "no") }
            try await SystemBudget.run { try await outbox.writeAhead(refused, send: refuse) }
        }
        #expect(await outbox.snapshot.map(\.idempotencyKey) == ["tc-measurement"], "a refusal leaves nothing behind")
    }

    @Test("every entry point the system budgets says so: all intents, the notification actions, the Watch actions")
    func entryPointsDeclareTheBudget() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HealthLog")
        let intents = try FileManager.default.contentsOfDirectory(
            at: root.appendingPathComponent("Intents"), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        var performs = 0
        for file in intents {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains("func perform() async throws") {
                performs += 1
                let next = index + 1 < lines.count ? lines[index + 1] : ""
                #expect(
                    next.contains("try await SystemBudget.run { try await performInBudget() }"),
                    "\(file.lastPathComponent): perform() must run its work in SystemBudget"
                )
            }
        }
        #expect(performs >= 17, "every intent's perform() was found")
        let handler = try String(contentsOf: root.appendingPathComponent("Services/NotificationService+Handler.swift"), encoding: .utf8)
        #expect(handler.contains("await SystemBudget.run {\n                await routeAction("))
        let watch = try String(contentsOf: root.appendingPathComponent("WatchConnectivity/WatchSessionCoordinator.swift"), encoding: .utf8)
        #expect(watch.contains("await SystemBudget.run { await self.outcome(of: action) }"))
        // The decision is not a parameter of the route any more.
        let writeAhead = try String(contentsOf: root.appendingPathComponent("Repositories/OutboxQueue+WriteAhead.swift"), encoding: .utf8)
        #expect(!writeAhead.contains("keepsRowWhenCancelled: Bool"))
    }

    // MARK: - Inside the app

    /// One way a take is written.
    private struct TakeRoute {
        let name: String
        let kind: OutboxQueue.Operation.Kind
        let run: @Sendable (MedicationsRepository) async throws -> Void
    }

    @Test("a take cancelled inside the app keeps its row too, on every take route: a tap on Take never vanishes")
    func takeCancelledInTheAppIsKept() async throws {
        let slotAhead = Self.slot.addingTimeInterval(8 * 3600)
        let routes = [
            TakeRoute(name: "the mark on the row", kind: .takeMedication) {
                _ = try await $0.record(intake: "intake-1", status: .taken, takenAt: WAFixture.takenAt)
            },
            TakeRoute(name: "the bulk take", kind: .takeMedication) {
                _ = try await $0.recordFromReminderReturningReceipt(
                    medicationId: "med-1", scheduledFor: Self.slot, status: .taken, takenAt: Self.slot.addingTimeInterval(300)
                )
            },
            TakeRoute(name: "the extra dose", kind: .logMedicationIntake) {
                _ = try await $0.recordFromReminderReturningReceipt(
                    medicationId: "med-1", scheduledFor: slotAhead, status: .taken, takenAt: Self.slot
                )
            }
        ]
        for route in routes {
            let (name, kind, write) = (route.name, route.kind, route.run)
            let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
            let canceled = WAFailingAPI(error: .canceled)
            #expect(!SystemBudget.isRunning)
            await #expect(throws: HLError.network(.writeCancelled), "\(name): reported as queued") {
                try await write(MedicationsRepository(api: canceled, outbox: outbox))
            }
            let key = try #require(canceled.log.all.first?.key)
            let row = try #require(await outbox.snapshot.first, "\(name): on disk")
            #expect(row.kind == kind, "\(name)")
            #expect(row.idempotencyKey == key, "\(name): the replay carries the key the first request left with")
            #expect(OutboxReplayService.unconfirmedSince(row.lastError) != nil, "\(name): for its undo; the server folds a dose by itself")
        }
        #expect(OutboxQueue.takeKinds == [.takeMedication, .logMedicationIntake])
    }

    @Test("outside the budget every other cancelled write drops its row: there the cancel is the app's own")
    func cancelledInTheAppDropsTheRow() async throws {
        let outbox = try WAFixture.queue(on: OutboxStore.makeInMemory())
        let op = try OutboxQueue.Operation(
            kind: .createMeasurement,
            payload: JSONEncoder.hlDefault.encode(Self.weight()),
            idempotencyKey: "tc-measurement"
        )
        await #expect(throws: CancellationError.self) {
            try await outbox.writeAhead(op) { throw CancellationError() }
        }
        await #expect(throws: HLError.canceled) {
            try await outbox.writeAhead(op) { throw HLError.canceled }
        }
        #expect(await outbox.snapshot.isEmpty)

        let canceled = WAFailingAPI(error: .canceled)
        await #expect(throws: HLError.canceled) {
            _ = try await AllergiesRepository(api: canceled, outbox: outbox)
                .create(AllergyCreate(substance: "Penicillin", category: .medication))
        }
        for write in Self.intentWrites(api: canceled, outbox: outbox) {
            await #expect(throws: (any Error).self, "\(write.name)") { try await write.run() }
        }
        #expect(await outbox.snapshot.isEmpty, "nothing is kept on a cancel the app made itself")
    }
}

// swiftlint:enable force_unwrapping
