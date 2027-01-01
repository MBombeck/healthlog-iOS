// swiftlint:disable force_unwrapping
#if !SWIFT_PACKAGE
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    private enum Surface { case card, reminder, history, form }

    /// Where a skip is tapped, and whether the server keeps takes. The form's
    /// route refuses the skip itself from 1.49.0 on, which the server here
    /// only plays for the bulk route.
    private let queuedSkips: [(Surface, Bool)] = [
        (.card, true), (.card, false), (.reminder, true), (.reminder, false), (.history, true), (.history, false), (.form, false)
    ]

    /// **A skip that comes after the dose was taken elsewhere never takes the
    /// take back.** `keepsTakes` is a server from 1.49.0 on, which refuses a
    /// skip that names a taken slot; an older one writes it, and either writes
    /// one that names the row.
    @MainActor
    @Suite("A late skip never takes a take back", .serialized)
    struct LateSkipTests {
        /// One medication with one dose of today, `r-11`.
        private final class Server: APIClientProtocol, Sendable {
            struct State {
                var status = "pending"
                var takenAt: Date?
                var writes: [String] = []
                var deletes: [String] = []
                var isOffline = false
                var showsToday = true
            }

            let slot: Date
            let keepsTakes: Bool
            let state = Mutex(State())

            init(slot: Date, keepsTakes: Bool) {
                self.slot = slot
                self.keepsTakes = keepsTakes
            }

            func takeElsewhere(at instant: Date = .now) {
                state.withLock {
                    $0.status = "taken"
                    $0.takenAt = instant
                }
            }

            func isOffline(_ value: Bool) {
                state.withLock { $0.isOffline = value }
            }

            func hidesToday() {
                state.withLock { $0.showsToday = false }
            }

            var holds: String {
                state.withLock { $0.status }
            }

            var writes: [String] {
                state.withLock { $0.writes }
            }

            func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
                let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let json = try state.withLock { state in
                    if state.isOffline { throw HLError.offline }
                    return answer(request.method.rawValue, request.path, body, query: request.query, &state)
                }
                return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
            }

            private func answer(
                _ method: String, _ path: String, _ body: [String: Any], query: [(String, String)], _ state: inout State
            ) -> String {
                let taken = state.takenAt.map { "\"\(iso($0))\"" } ?? "null"
                switch (method, path) {
                case ("GET", "/api/medications/intake"):
                    return state.showsToday
                        ? #"[{"id":"r-11","medicationId":"m1","scheduledAt":"\#(iso(slot))","takenAt":\#(taken),"status":"\#(state.status)"}]"#
                        : "[]"
                case ("GET", "/api/medications/m1/dose-history"):
                    let intake = state.takenAt == nil ? "null"
                        : #"{"id":"r-11","scheduledFor":"\#(iso(slot))","takenAt":\#(taken),"skipped":false}"#
                    return #"{"from":"\#(iso(slot))","to":"\#(iso(slot))","rows":[{"kind":"slot","at":"\#(iso(slot))","#
                        + #""status":"\#(state.takenAt == nil ? "upcoming" : "taken_on_time")","intake":\#(intake)}]}"#
                case ("POST", "/api/medications/intake/bulk"):
                    let entry = (body["entries"] as? [[String: Any]])?.first ?? [:]
                    if keepsTakes, state.status == "taken" {
                        return #"{"entries":[{"index":0,"status":"alreadyTaken","id":"r-11","takenAt":\#(taken),"takenVia":"APP"}]}"#
                    }
                    write(entry, &state)
                    return #"{"entries":[{"index":0,"status":"updated","id":"r-11","slotInstant":"\#(iso(slot))"}]}"#
                case ("GET", _):
                    // Whatever else the store reads after a mark (the card's
                    // compliance) is a read, never a write of the dose.
                    return "{}"
                case ("DELETE", _):
                    state.deletes.append(query.map(\.0).sorted().joined(separator: ","))
                    state.status = "pending"
                    return "{}"
                default:
                    write(body, &state)
                    let written = state.takenAt.map { "\"\(iso($0))\"" } ?? "null"
                    return #"{"id":"r-11","medicationId":"m1","scheduledFor":"\#(iso(slot))","takenAt":\#(written),"#
                        + #""skipped":\#(state.status == "skipped"),"syncVersion":2}"#
                }
            }

            private func write(_ body: [String: Any], _ state: inout State) {
                let isSkip = body["skipped"] as? Bool == true || body["status"] as? String == "skipped"
                state.status = isSkip ? "skipped" : "taken"
                state.takenAt = isSkip ? nil : .now
                state.writes.append(state.status + (body["replacesTake"] == nil ? "" : "+replacesTake"))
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
        }

        private struct World {
            let server: Server
            let outbox: OutboxQueue
            let repo: MedicationsRepository
            let store: MedicationsStore
            let replay: OutboxReplayService
            let slot: Date

            @MainActor
            init(keepsTakes: Bool) async throws {
                slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 3600).rounded())
                server = Server(slot: slot, keepsTakes: keepsTakes)
                let suite = "late-skip-\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                if keepsTakes { MedicationCapabilities.record([.bulkAlreadyTaken, .undoPrecondition], defaults: defaults) }
                let ledger = ResolvedDoseLedger(
                    url: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).json")
                )
                outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
                repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ledger)
                await repo.useCapabilitySuite(suite)
                store = MedicationsStore(repo: repo)
                store.contract.capabilityDefaults = defaults
                store.resolvedDoseLedger = ledger
                replay = OutboxReplayService(
                    outbox: outbox,
                    measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                    moodRepo: MoodRepository(api: server, outbox: outbox),
                    medicationsRepo: repo,
                    currentUserProvider: { "user-1" }
                )
                show(.pending)
            }

            /// What the phone's list says.
            @MainActor
            func show(_ status: IntakeStatus) {
                store._testForceSet(todayIntakes: [MedicationIntake(
                    id: "r-11", medicationId: "m1", scheduledAt: slot,
                    takenAt: status == .taken ? .now : nil, status: status,
                    doseState: ServerDoseState(state: "due", slotInstant: slot)
                )])
            }
        }

        private func skip(_ surface: Surface, in world: World) async {
            switch surface {
            case .card:
                _ = await world.store.markIntakeQuick(intakeId: "r-11", status: .skipped)
            case .reminder:
                _ = try? await world.repo.recordFromReminder(medicationId: "m1", scheduledFor: world.slot, status: .skipped)
            case .history:
                _ = await world.store.markIntakeRetroactively(
                    medicationId: "m1", eventId: "r-11", status: .skipped, scheduledAt: world.slot
                )
            case .form:
                _ = await world.store.logIntakeFree(medicationId: "m1", takenAt: .now, skipped: true, scheduledFor: world.slot)
            }
        }

        @Test("a skip that waited offline is dropped when the dose was taken meanwhile", arguments: queuedSkips)
        fileprivate func queuedSkip(surface: Surface, keepsTakes: Bool) async throws {
            let world = try await World(keepsTakes: keepsTakes)
            world.server.isOffline(true)
            await skip(surface, in: world)
            try #require(await world.outbox.snapshot.count == 1)

            world.server.isOffline(false)
            world.server.takeElsewhere()
            await world.replay.runOnce()
            #expect(world.server.holds == "taken")
            #expect(world.server.writes.isEmpty)
            #expect(await world.outbox.snapshot.isEmpty, "there is nothing left to deliver")
            #expect(await world.outbox.deadLetterCount == 0)
        }

        @Test("a skip that waited for an open dose goes out", arguments: queuedSkips)
        fileprivate func queuedSkipOfAnOpenDose(surface: Surface, keepsTakes: Bool) async throws {
            let world = try await World(keepsTakes: keepsTakes)
            world.server.isOffline(true)
            await skip(surface, in: world)
            world.server.isOffline(false)
            await world.replay.runOnce()
            #expect(world.server.writes == ["skipped"])
            #expect(await world.outbox.snapshot.isEmpty)
        }

        @Test("online, a skip from an old list goes out by its slot, and the server keeps the take")
        func onlineSkip() async throws {
            let world = try await World(keepsTakes: true)
            world.server.takeElsewhere()
            await skip(.card, in: world)
            #expect(world.server.holds == "taken")
            #expect(world.store.todayIntakes.first?.status == .taken, "and the phone knows it now")
            #expect(await world.outbox.snapshot.isEmpty)
        }

        @Test("update path: a skip 1.7.3 queued by its row does not take a take back", arguments: [true, false])
        func skipFromEarlierBuild(isPlaceable: Bool) async throws {
            let world = try await World(keepsTakes: true)
            let body = MedicationsRepository.IntakeUpdate(intakeId: "r-11", status: "skipped", takenAt: .now)
            try await world.outbox.enqueue(OutboxQueue.Operation(
                kind: .takeMedication, payload: JSONEncoder.hlDefault.encode(body), idempotencyKey: "old-1"
            ))
            // Neither today's list nor the ledger names the row: it is kept
            // back, never sent on the chance.
            if !isPlaceable { world.server.hidesToday() }
            world.server.takeElsewhere()
            await world.replay.runOnce()
            #expect(world.server.holds == "taken")
            #expect(world.server.writes.isEmpty)
            #expect(await world.outbox.deadLetterCount == (isPlaceable ? 0 : 1))
        }

        @Test("a take the person changes to skipped is changed, online and from the outbox", arguments: [true, false], [true, false])
        func onPurpose(isOnline: Bool, inHistory: Bool) async throws {
            let world = try await World(keepsTakes: true)
            world.server.takeElsewhere(at: .now.addingTimeInterval(-600))
            world.show(.taken)
            world.server.isOffline(!isOnline)
            if inHistory {
                _ = await world.store.markIntakeRetroactively(
                    medicationId: "m1", eventId: "r-11", status: .skipped, scheduledAt: world.slot, wasTaken: true
                )
            } else {
                await skip(.card, in: world)
            }
            world.server.isOffline(false)
            await world.replay.runOnce()
            #expect(world.server.writes == ["skipped"], "and the note of the intent stays on the phone")
        }

        @Test("undoing a take of a skipped dose puts the skip back")
        func undoneTake() async throws {
            let world = try await World(keepsTakes: true)
            world.show(.skipped)
            let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-11", status: .taken)
            try await world.store.undoIntakeMark(#require(undo))
            #expect(world.server.writes == ["taken", "skipped"])
        }

        @Test("undoing a skip that was written by its slot opens the dose again")
        func undoneSkip() async throws {
            let world = try await World(keepsTakes: true)
            let (_, undo) = await world.store.markIntakeQuickReturningUndo(intakeId: "r-11", status: .skipped)
            try await world.store.undoIntakeMark(#require(undo))
            #expect(world.server.holds == "pending")
            #expect(world.server.state.withLock { $0.deletes } == ["expectedIdempotencyKey"])
        }

        @Test("a skip or \"later\" from the wrist does not reach a dose the phone shows as taken", arguments: [
            IntakeStatus.skipped, .snoozed
        ])
        func wrist(status: IntakeStatus) async throws {
            let world = try await World(keepsTakes: true)
            world.show(.taken)
            let outcome = await AppContainer.markWatchIntake(intakeId: "r-11", status: status, at: .now, in: world.store)
            #expect(!outcome.didLand)
            #expect(world.server.writes.isEmpty)
        }
    }
#endif
// swiftlint:enable force_unwrapping
