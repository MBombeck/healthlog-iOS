#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **A dose never stands open longer than until the server's answer.**
    /// Whatever became of a queued write, the surfaces show the server's day
    /// after the pass.
    @Suite("Queued dose writes: the server's answer decides what is shown", .serialized, .mockURLSession)
    @MainActor
    struct OutboxDosesSettledTests {
        private nonisolated static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)
        private nonisolated static let own = slot.addingTimeInterval(300)
        private nonisolated static let foreign = slot.addingTimeInterval(900)

        enum Write: String, CaseIterable {
            case undoOfOwnTakeNotFound, deleteFromHistory, skip, later, edit, freeIntake, wristTake
        }

        private struct World {
            let server = IntakeServer()
            let store: MedicationsStore
            let outbox: OutboxQueue
            let replay: OutboxReplayService
            let ledger: URL

            @MainActor
            init(taken: Bool) async throws {
                server.state.withLock {
                    $0.is151 = true
                    $0.answersEveryRead = true
                    $0.rows = [.init(id: "row-1", slot: slot, takenAt: taken ? own : nil)]
                }
                let suite = "tests.doses-settled"
                MedicationCapabilities.record(
                    [.undoPrecondition, .bulkAlreadyTaken, .statusAlreadyTaken, .editPrecondition], defaults: UserDefaults(suiteName: suite)
                )
                ledger = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString).json")
                outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "user-1" })
                let repo = MedicationsRepository(
                    api: server, outbox: outbox, ownDoseLedger: ResolvedDoseLedger(url: ledger), capabilitySuite: suite
                )
                store = MedicationsStore(repo: repo)
                store.contract.capabilityDefaults = UserDefaults(suiteName: suite)
                store.resolvedDoseLedger = ResolvedDoseLedger(url: ledger)
                replay = OutboxReplayService(
                    outbox: outbox,
                    measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                    moodRepo: MoodRepository(api: server, outbox: outbox),
                    medicationsRepo: repo,
                    currentUserProvider: { "user-1" },
                    // Past every back-off and the wait for a lost answer.
                    clock: { .now.addingTimeInterval(600) }
                )
                replay.setDosesSettledNotifier { [store] in await store.readTodayAfterOutbox() }
                try await store._testForceSet(todayIntakes: repo.todayIntakes())
            }

            /// Taps `write` without a connection.
            @MainActor
            func queue(_ write: Write) async throws {
                server.set(down: .offline)
                switch write {
                case .undoOfOwnTakeNotFound:
                    server.set(answerLost: .network(.timeout))
                    let (_, undo) = await store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)
                    server.set(down: .offline)
                    try await store.undoIntakeMark(#require(undo))
                    #expect(store.todayIntakes.first?.status == .pending)
                case .deleteFromHistory:
                    let seen = SeenIntake(takenAt: own, skipped: false, syncVersion: server.row?.version)
                    _ = await store.deleteIntake(medicationId: "med-1", eventId: "row-1", seen: seen, slotAt: slot)
                    #expect(!store.todayIntakes.contains { $0.status == .taken })
                case .skip:
                    _ = await store.markIntakeQuick(intakeId: "row-1", status: .skipped)
                case .later:
                    _ = await store.markIntakeQuick(intakeId: "row-1", status: .snoozed)
                case .edit:
                    _ = await store.updateIntake(medicationId: "med-1", eventId: "row-1", patch: .init(status: "skipped", takenAt: nil))
                case .freeIntake:
                    _ = await store.logIntakeFree(medicationId: "med-1", takenAt: .now, skipped: false, scheduledFor: nil)
                case .wristTake:
                    _ = await AppContainer.markWatchIntakeReturningUndo(intakeId: "row-1", status: .taken, at: .now, in: store)
                }
                #expect(await outbox.snapshot.count == 1)
            }

            /// Someone else was first, or the server refuses for good.
            func meanwhile(_ write: Write) {
                switch write {
                case .edit, .freeIntake:
                    server.state.withLock { $0.refusesWrites = true }
                default:
                    server.change("row-1") {
                        $0.takenAt = foreign
                        $0.key = "telegram"
                    }
                }
                server.set()
            }

            @MainActor
            func expectTheServersDay() async throws {
                let day = try await store.repo.todayIntakes()
                #expect(store.todayIntakes.map(\.id) == day.map(\.id))
                #expect(store.todayIntakes.map(\.status) == day.map(\.status))
                #expect(store.todayIntakes.map(\.takenAt) == day.map(\.takenAt))
            }
        }

        @Test("a write that ends other than asked", arguments: Write.allCases)
        func endsOtherwise(write: Write) async throws {
            let world = try await World(taken: write == .deleteFromHistory || write == .edit)
            defer { try? FileManager.default.removeItem(at: world.ledger) }
            try await world.queue(write)
            world.meanwhile(write)
            await world.replay.runOnce()
            #expect(await world.outbox.snapshot.isEmpty, "settled")
            try await world.expectTheServersDay()
            if write != .freeIntake {
                #expect(world.store.todayIntakes.first?.status == .taken, "taken on the server, so never shown open")
            }
        }

        @Test("nothing is read while the write still waits, and once when several settle")
        func readsOnce() async throws {
            let world = try await World(taken: false)
            defer { try? FileManager.default.removeItem(at: world.ledger) }
            try await world.queue(.skip)
            _ = await world.store.logIntakeFree(medicationId: "med-1", takenAt: .now, skipped: false, scheduledFor: nil)
            await world.replay.runOnce()
            #expect(world.store.dosesSettledByOutbox == 0)
            world.server.set()
            await world.replay.runOnce()
            #expect(world.store.dosesSettledByOutbox == 1)
            await world.replay.runOnce()
            #expect(world.store.dosesSettledByOutbox == 1)
        }

        @Test("the app wires it: a settled dose reaches the medications store")
        func wiring() async {
            MockURLProtocol.install { _ in throw URLError(.notConnectedToInternet) }
            let container = AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: "https://doses-settled.healthlog.local"),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: InMemoryKeychain(),
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: .mock()
            )
            let before = container.medicationsStore.dosesSettledByOutbox
            await container.outboxReplay.noteDoseSettled(.init(kind: .deleteIntake, payload: Data()))
            await container.outboxReplay.publishSettledDoses()
            #expect(container.medicationsStore.dosesSettledByOutbox == before + 1)
            await container.outboxReplay.noteDoseSettled(.init(kind: .createMeasurement, payload: Data()))
            await container.outboxReplay.publishSettledDoses()
            #expect(container.medicationsStore.dosesSettledByOutbox == before + 1)
        }

        @Test("every kind that changes a dose is on the list")
        func kinds() {
            #expect(OutboxReplayService.doseChangingKinds == [
                .takeMedication, .logMedicationIntake, .updateIntake, .deleteIntake, .undoUnansweredIntake
            ])
        }
    }

#endif
