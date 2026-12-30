#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **Undo of a mark whose answer never came, on the surfaces.** The dose is
    /// open on screen at once; the outbox holds the undo and no longer the mark.
    /// What the server does with it is in `UnansweredIntakeUndoTests`.
    @Suite("Undo of a mark without an answer", .serialized)
    @MainActor
    struct UnansweredMarkUndoStoreTests {
        private nonisolated static let med = "med-u"
        private nonisolated static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)

        /// Every request fails the same way and is noted.
        private final class API: APIClientProtocol, Sendable {
            let failure: Mutex<HLError>
            let requests = Mutex<[String]>([])

            init(_ error: HLError) {
                failure = Mutex(error)
            }

            var writes: [String] {
                requests.withLock { $0.filter { !$0.hasPrefix("GET") } }
            }

            func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
                requests.withLock { $0.append("\(request.method.rawValue) \(request.path)") }
                throw failure.withLock { $0 }
            }

            func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
                _ = try await send(request)
            }

            func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
                throw HLError.offline
            }
        }

        private struct Rig {
            let api: API
            let store: MedicationsStore
            let repo: MedicationsRepository
            let outbox: OutboxQueue
            let undo: UndoCoordinator
            let files: [URL]

            @MainActor
            init(_ error: HLError, rows: [MedicationIntake]) throws {
                api = API(error)
                outbox = try OutboxQueue(inMemory: true)
                repo = MedicationsRepository(api: api, outbox: outbox)
                undo = UndoCoordinator()
                store = MedicationsStore(repo: repo, undoCoordinator: undo)
                files = ["ledger", "takes"]
                    .map { FileManager.default.temporaryDirectory.appendingPathComponent("\($0)-\(UUID().uuidString).json") }
                store.resolvedDoseLedger = ResolvedDoseLedger(url: files[0])
                store.externalTakeLog = ExternalTakeLog(url: files[1])
                store._testForceSet(todayIntakes: rows)
            }

            func cleanUp() {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }

            var queued: [OutboxQueue.Operation.Kind] {
                get async { await outbox.snapshot.map(\.kind) }
            }
        }

        private static func row(_ status: IntakeStatus = .pending, key: String? = nil) -> MedicationIntake {
            MedicationIntake(
                id: "row-1", medicationId: med, scheduledAt: slot, takenAt: status == .taken ? slot.addingTimeInterval(60) : nil,
                status: status, idempotencyKey: key
            )
        }

        private nonisolated static let maybeLanded: [HLError] = [.network(.timeout), .server(status: 503, code: nil, message: "")]

        @Test("the card: the dose is open at once, and the undo waits for the server", arguments: maybeLanded)
        func card(lost: HLError) async throws {
            let rig = try Rig(lost, rows: [Self.row()])
            defer { rig.cleanUp() }
            let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)
            #expect(outcome == .queued)

            try await rig.store.undoIntakeMark(#require(undo))

            #expect(rig.store.todayIntakes.map(\.status) == [.pending])
            #expect(rig.store.resolvedDoseLedger.read().isEmpty)
            #expect(await rig.queued == [.undoUnansweredIntake])
            #expect(rig.api.writes == ["POST /api/medications/intake"], "nothing is deleted on the chance")
            #expect(rig.store.error == nil)
        }

        @Test("a dose without a row: the same", arguments: maybeLanded)
        func placeholder(lost: HLError) async throws {
            let rig = try Rig(lost, rows: [])
            defer { rig.cleanUp() }
            let id = MedicationIntake.synthesizedPlaceholderID(medicationId: Self.med, scheduledAt: Self.slot)
            let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: id, status: .taken)
            #expect(outcome == .queued)

            try await rig.store.undoIntakeMark(#require(undo))

            #expect(!rig.store.todayIntakes.contains { $0.status == .taken })
            #expect(await rig.queued == [.undoUnansweredIntake])
        }

        @Test("taken again before the undo is through: written by the slot, behind the undo")
        func takenAgain() async throws {
            let rig = try Rig(.network(.timeout), rows: [Self.row()])
            defer { rig.cleanUp() }
            let (_, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)
            try await rig.store.undoIntakeMark(#require(undo))

            let (outcome, second) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)

            #expect(outcome == .queued)
            #expect(rig.store.todayIntakes.map(\.status) == [.taken])
            #expect(await rig.queued == [.undoUnansweredIntake, .takeMedication])
            #expect(await rig.outbox.snapshot.last?.intakeMark?.keyIsOnRow == true, "the undo deletes the row this take would name")
            #expect(rig.api.writes.count == 1, "it does not go out past the undo")

            try await rig.store.undoIntakeMark(#require(second))
            #expect(await rig.queued == [.undoUnansweredIntake])
            #expect(rig.store.todayIntakes.map(\.status) == [.pending])
        }

        @Test("the wrist and the notification: the take is still waiting when the app offers the undo", arguments: [true, false])
        func external(fromTheWrist: Bool) async throws {
            let key = IdempotencyKey()
            let rig = try Rig(.network(.timeout), rows: [Self.row(.taken, key: fromTheWrist ? nil : key.raw)])
            defer { rig.cleanUp() }
            if fromTheWrist {
                _ = try? await rig.repo.record(
                    intake: "row-1", status: .taken, takenAt: .now, dose: .init(medicationId: Self.med, slotAt: Self.slot),
                    idempotencyKey: key
                )
            } else {
                _ = try? await rig.repo.recordFromReminder(
                    medicationId: Self.med,
                    scheduledFor: Self.slot,
                    status: .taken,
                    idempotencyKey: key
                )
            }
            #expect(await rig.queued == [.takeMedication])
            rig.store.externalTakeLog.record(
                medicationId: Self.med, scheduledFor: Self.slot, source: fromTheWrist ? .watch : .notification,
                binding: .init(rowID: nil, idempotencyKey: key.raw),
                mark: fromTheWrist ? UnansweredIntake(
                    medicationId: Self.med, writeKey: key.raw, rowId: "row-1", slotAt: Self.slot, keyIsOnRow: false
                ) : nil
            )

            rig.store.offerUndoForExternalTake()
            await rig.undo.performUndo()

            #expect(rig.store.todayIntakes.map(\.status) == [.pending])
            #expect(await rig.queued == [.undoUnansweredIntake])
            #expect(!rig.api.writes.contains { $0.hasPrefix("DELETE") })
        }

        @Test("a take set to skipped and back: never sent, nothing is written; maybe landed, the undo waits with the take in it")
        func backToWhatItWas() async throws {
            for (error, waiting) in [(HLError.offline, []), (.network(.timeout), [OutboxQueue.Operation.Kind.undoUnansweredIntake])] {
                let rig = try Rig(error, rows: [Self.row(.taken)])
                defer { rig.cleanUp() }
                let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .skipped)
                #expect(outcome == .queued)

                try await rig.store.undoIntakeMark(#require(undo))

                #expect(rig.store.todayIntakes == [Self.row(.taken)])
                #expect(rig.api.writes.count == 1)
                #expect(await rig.queued == waiting, "the skip never goes out after it")
            }
        }
    }

#endif
