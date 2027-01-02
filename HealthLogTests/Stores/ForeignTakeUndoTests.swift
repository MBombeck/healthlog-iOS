#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **An undo never removes what someone else recorded.** Two ways did: the
    /// DELETE after a lost answer named no condition, and the one for a take
    /// from the wrist named the version and key of the row it had just read,
    /// which always match.
    @MainActor
    @Suite("An undo names its own take, never the row it read", .serialized)
    struct ForeignTakeUndoTests {
        /// One medication with one dose of today, `r-1`, on a server that
        /// checks what a DELETE is about (1.49.0 on).
        private final class Server: APIClientProtocol, Sendable {
            struct State {
                var takenAt: Date?
                var version = 1
                var key: String?
                var deletes: [String] = []
                var fails: HLError?
                var losesAnswer = false
            }

            let slot: Date
            /// 1.51 keeps the key of a write by row, 1.49 and 1.50 do not.
            let keepsKey: Bool
            let state = Mutex(State())

            init(slot: Date, keepsKey: Bool) {
                self.slot = slot
                self.keepsKey = keepsKey
            }

            func set(fails: HLError? = nil, losesAnswer: Bool = false) {
                state.withLock {
                    $0.fails = fails
                    $0.losesAnswer = losesAnswer
                }
            }

            func takeElsewhere() {
                state.withLock {
                    $0.takenAt = slot.addingTimeInterval(600)
                    $0.version += 1
                    $0.key = "telegram"
                }
            }

            func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
                let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let json = try state.withLock { state in
                    if let error = state.fails { throw error }
                    let answer = try answer(request.method.rawValue, request.path, body, request.query, request.idempotencyKey.raw, &state)
                    if state.losesAnswer, request.method != .get { throw HLError.network(.timeout) }
                    return answer
                }
                return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
            }

            private func answer(
                _ method: String, _ path: String, _ body: [String: Any], _ query: [(String, String)], _ key: String, _ state: inout State
            ) throws -> String {
                switch (method, path) {
                case ("DELETE", _):
                    state.deletes.append(query.map(\.0).joined(separator: ","))
                    for (name, value) in query
                        where value != (name == "expectedSyncVersion" ? String(state.version) : state.key ?? "none")
                    {
                        throw HLError.server(status: 409, code: IntakeUndoPrecondition.changedSinceSeenCode, message: "changed")
                    }
                    state.takenAt = nil
                    state.version += 1
                    return "{}"
                case ("POST", "/api/medications/intake/bulk"):
                    write(key: ((body["entries"] as? [[String: Any]])?.first?["idempotencyKey"] as? String) ?? key, &state)
                    return #"{"entries":[{"index":0,"status":"updated","id":"r-1","slotInstant":"\#(iso(slot))"}]}"#
                case ("POST", "/api/medications/intake"):
                    write(key: keepsKey ? key : state.key, &state)
                    return row(state, taken: #""skipped":false"#)
                case ("GET", "/api/medications/intake"):
                    return "[" + row(state, taken: #""status":"\#(state.takenAt == nil ? "pending" : "taken")""#) + "]"
                case ("GET", _):
                    return "[]"
                default:
                    return "{}"
                }
            }

            private func write(key: String?, _ state: inout State) {
                state.takenAt = .now
                state.version += 1
                state.key = key
            }

            private func row(_ state: State, taken: String) -> String {
                #"{"id":"r-1","medicationId":"m1","scheduledAt":"\#(iso(slot))","scheduledFor":"\#(iso(slot))","#
                    + #""takenAt":\#(state.takenAt.map { "\"\(iso($0))\"" } ?? "null"),"syncVersion":\#(state.version),\#(taken)}"#
            }

            private func iso(_ date: Date) -> String {
                date.formatted(.iso8601)
            }

            func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
                _ = try await send(request)
            }

            func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
                throw HLError.unknown("unused")
            }

            var isTaken: Bool {
                state.withLock { $0.takenAt != nil }
            }

            var deletes: [String] {
                state.withLock { $0.deletes }
            }
        }

        private struct World {
            let server: Server
            let store: MedicationsStore
            let undo: UndoCoordinator
            let outbox: OutboxQueue
            let replay: OutboxReplayService
            let slot: Date
            let files: [URL]

            @MainActor
            init(keepsKey: Bool) async throws {
                slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded())
                server = Server(slot: slot, keepsKey: keepsKey)
                let suite = "tests.foreign-take-undo"
                let defaults = try #require(UserDefaults(suiteName: suite))
                MedicationCapabilities.record([.bulkAlreadyTaken, .undoPrecondition], defaults: defaults)
                files = ["ledger", "takes"].map {
                    FileManager.default.temporaryDirectory.appendingPathComponent("\($0)-\(UUID().uuidString).json")
                }
                let ledger = ResolvedDoseLedger(url: files[0])
                outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
                let repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ledger)
                await repo.useCapabilitySuite(suite)
                undo = UndoCoordinator()
                store = MedicationsStore(repo: repo, undoCoordinator: undo)
                store.contract.capabilityDefaults = defaults
                store.resolvedDoseLedger = ledger
                store.externalTakeLog = ExternalTakeLog(url: files[1])
                replay = OutboxReplayService(
                    outbox: outbox,
                    measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                    moodRepo: MoodRepository(api: server, outbox: outbox),
                    medicationsRepo: repo,
                    currentUserProvider: { "user-1" },
                    attemptBackoff: 0,
                    onDiscarded: { [store] in await store.readTodayAfterRefusedDelete($0) }
                )
                store._testForceSet(todayIntakes: [MedicationIntake(id: "r-1", medicationId: "m1", scheduledAt: slot, status: .pending)])
            }

            func cleanUp() {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }

            /// "Taken" on the wrist, noted for the next open as the app does.
            @MainActor
            func takeOnTheWrist() async -> MedicationsStore.WriteOutcome {
                let result = await AppContainer.markWatchIntakeReturningUndo(intakeId: "r-1", status: .taken, at: .now, in: store)
                store.externalTakeLog.record(
                    medicationId: "m1", scheduledFor: slot, source: .watch,
                    binding: result.undo.flatMap(AppContainer.externalTakeBinding(for:))
                )
                return result.outcome
            }

            /// The app comes to the front: today is read, the undo is offered.
            @MainActor
            func open() async throws -> Bool {
                try await store._testForceSet(todayIntakes: store.repo.todayIntakes())
                #expect(store.todayIntakes.first?.status == (server.isTaken ? .taken : .pending))
                store.offerUndoForExternalTake()
                return undo.current != nil
            }
        }

        // MARK: - The two findings

        @Test("the card: the answer was lost, the queue is through, and someone else took the dose", arguments: [true, false])
        func lostAnswer(keepsKey: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            world.server.set(losesAnswer: true)
            let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-1", status: .taken)
            #expect(outcome == .queued)
            world.server.set()
            await world.replay.runOnce()
            world.server.takeElsewhere()

            try await world.store.undoIntakeMark(#require(undo))
            #expect(world.server.isTaken)
            #expect(world.server.deletes == ["expectedIdempotencyKey"])
            #expect(
                world.store.todayIntakes.first?.takenAt == world.slot.addingTimeInterval(600),
                "the server's take, not only ours put back"
            )
            #expect(world.store.error == IntakeUndoPrecondition.changedSinceSeenNotice)
        }

        /// Shown open while the server has the take, the dose could be taken
        /// twice.
        @Test("the DELETE waited too, and the server refuses it: the dose is taken again at once", arguments: [true, false])
        func refusedFromTheQueue(takenElsewhere: Bool) async throws {
            let world = try await World(keepsKey: false)
            defer { world.cleanUp() }
            world.server.set(losesAnswer: true)
            let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-1", status: .taken)
            world.server.set()
            await world.replay.runOnce()
            #expect(await world.outbox.snapshot.isEmpty)
            if takenElsewhere { world.server.takeElsewhere() }
            world.server.set(fails: .offline)
            try await world.store.undoIntakeMark(#require(undo))
            #expect(world.store.todayIntakes.first?.status == .pending)
            #expect(await world.outbox.snapshot.map(\.kind) == [.deleteIntake])

            world.server.set()
            await world.replay.runOnce()
            for _ in 0 ..< 200 where world.store.todayIntakes.first?.status != .taken {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(world.store.todayIntakes.first?.status == .taken)
            #expect(world.server.isTaken)
            #expect(await world.outbox.snapshot.isEmpty)
        }

        @Test("only a refused delete of an intake reads today again", arguments: [
            (OutboxDiscardNotice(kind: "deleteIntake", reason: .serverRejected), true),
            (OutboxDiscardNotice(kind: "deleteIntake", reason: .payloadUnreadable), false),
            (OutboxDiscardNotice(kind: "createMeasurement", reason: .serverRejected), false)
        ])
        func whichRefusals(notice: OutboxDiscardNotice, reads: Bool) async throws {
            let world = try await World(keepsKey: false)
            defer { world.cleanUp() }
            world.server.takeElsewhere()
            world.store.readTodayAfterRefusedDelete([notice])
            for _ in 0 ..< (reads ? 200 : 20) where world.store.todayIntakes.first?.status != .taken {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(world.store.todayIntakes.first?.status == (reads ? .taken : .pending))
        }

        @Test("the wrist: the take waited, and someone else has the dose by the next open", arguments: [true, false], [true, false])
        func wristWaited(keepsKey: Bool, landed: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            world.server.set(fails: landed ? nil : .offline, losesAnswer: landed)
            #expect(await world.takeOnTheWrist() == .queued)
            world.server.set()
            await world.replay.runOnce()
            world.server.takeElsewhere()

            #expect(try await !world.open(), "whose take stands there is not known")
            #expect(world.server.deletes.isEmpty)
        }

        @Test("the wrist: the take landed, and someone else changed the dose before the next open", arguments: [true, false])
        func wristChangedSince(keepsKey: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            #expect(await world.takeOnTheWrist() == .success)
            world.server.takeElsewhere()

            #expect(try await world.open())
            await world.undo.performUndo()
            #expect(world.server.isTaken)
            #expect(world.server.deletes == ["expectedSyncVersion"])
        }

        // MARK: - With a good connection every undo works as before

        @Test("the card", arguments: [true, false])
        func card(keepsKey: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            let (outcome, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-1", status: .taken)
            #expect(outcome == .success)
            try await world.store.undoIntakeMark(#require(undo))
            #expect(!world.server.isTaken)
            #expect(world.server.deletes == ["expectedSyncVersion"])
        }

        @Test("the wrist", arguments: [true, false])
        func wrist(keepsKey: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            #expect(await world.takeOnTheWrist() == .success)
            #expect(try await world.open())
            await world.undo.performUndo()
            #expect(!world.server.isTaken)
            #expect(world.store.error == nil)
        }

        @Test("notification, widget, Live Activity and alarm write by slot, and the row has their key", arguments: [true, false])
        func bySlot(keepsKey: Bool) async throws {
            let world = try await World(keepsKey: keepsKey)
            defer { world.cleanUp() }
            let key = IdempotencyKey()
            let receipt = try await world.store.repo.recordFromReminderReturningReceipt(
                medicationId: "m1", scheduledFor: world.slot, status: .taken, idempotencyKey: key
            )
            world.store.externalTakeLog.record(
                medicationId: "m1", scheduledFor: world.slot, source: .notification,
                binding: .forCommit(error: nil, receipt: receipt, idempotencyKey: key.raw)
            )
            #expect(try await world.open())
            await world.undo.performUndo()
            #expect(!world.server.isTaken)
            #expect(world.server.deletes == ["expectedIdempotencyKey"])
        }

        @Test("a lost answer on a server that keeps the key: the take is ours and goes")
        func lostAnswerOwnTake() async throws {
            let world = try await World(keepsKey: true)
            defer { world.cleanUp() }
            world.server.set(losesAnswer: true)
            let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-1", status: .taken)
            world.server.set()
            await world.replay.runOnce()
            try await world.store.undoIntakeMark(#require(undo))
            #expect(!world.server.isTaken)
        }

        // MARK: - The log of 1.7.3

        @Test("entries of 1.7.3: a take by slot is offered and goes, a wrist take noted by its row alone is not offered", arguments: [
            true, false
        ])
        func oldLog(fromTheWrist: Bool) async throws {
            let world = try await World(keepsKey: false)
            defer { world.cleanUp() }
            world.server.state.withLock {
                $0.takenAt = .now
                $0.key = fromTheWrist ? nil : "own"
            }
            let slot = world.slot.formatted(.iso8601)
            let at = Date.now.addingTimeInterval(-60).formatted(.iso8601)
            let own = fromTheWrist ? "" : #","idempotencyKey":"own""#
            let json = #"[{"medicationId":"m1","scheduledFor":"\#(slot)","source":"\#(fromTheWrist ? "watch" : "widget")","#
                + #""at":"\#(at)","rowID":"r-1"\#(own)}]"#
            try Data(json.utf8).write(to: world.files[1])
            #expect(world.store.externalTakeLog.read().count == 1, "still readable")

            #expect(try await world.open() == !fromTheWrist)
            await world.undo.performUndo()
            #expect(world.server.isTaken == fromTheWrist)
        }
    }
#endif
