// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Review of build 331: a take that is taken back leaves every surface,
    /// whichever way it was taken back.**
    ///
    /// Beta 328 made that true for a delete from "All entries". The other three
    /// ways each did less: the undo of an external take (notification, widget,
    /// Live Activity) named no slot, so the ledger kept its entry and the next
    /// read inside the flight margin folded the dose back as taken; the undo of
    /// an own mark cleared the ledger by write key only and read nothing; and a
    /// delete that went to the outbox cleared neither row nor ledger. All four
    /// now end in `finishIntakeTakenBack`, and each is driven here.
    @Suite("A take that is taken back leaves every surface", .serialized)
    @MainActor
    struct IntakeTakenBackTests {
        private nonisolated static let medicationID = "med-e"
        private nonisolated static let eventID = "evt-server-1"
        private nonisolated static let writeKey = "key-own-take"
        /// 2026-11-26 21:13Z.
        private nonisolated static let slot = Date(timeIntervalSince1970: 1_795_727_580)
        private nonisolated static let takenAt = slot.addingTimeInterval(120)

        private static var shadowID: String {
            MedicationIntake.synthesizedPlaceholderID(medicationId: medicationID, scheduledAt: slot)
        }

        /// The optimistic row of a mark on the card.
        private static func shadow() -> MedicationIntake {
            MedicationIntake(id: shadowID, medicationId: medicationID, scheduledAt: slot, takenAt: takenAt, status: .taken)
        }

        /// The server's row of the take, as today's list carries it.
        private static func serverRow() -> MedicationIntake {
            MedicationIntake(
                id: eventID,
                medicationId: medicationID,
                scheduledAt: slot,
                takenAt: takenAt,
                status: .taken,
                syncVersion: 3,
                idempotencyKey: writeKey
            )
        }

        /// What an own take leaves in the shared ledger.
        private static func ownEntry(writeKey: String = writeKey, slot: Date = slot) -> ResolvedDose {
            ResolvedDose(
                medicationId: medicationID,
                slotAt: slot,
                takenAt: takenAt,
                source: "IOS",
                intakeId: eventID,
                outcome: .taken,
                origin: ResolvedDose.ownWriteOrigin,
                writeKey: writeKey
            )
        }

        /// A confirmation of the same take that came by push (no origin).
        private static func pushedEntry() -> ResolvedDose {
            ResolvedDose(medicationId: medicationID, slotAt: slot, takenAt: takenAt, source: "WEB", intakeId: eventID, outcome: .taken)
        }

        private struct Rig {
            let store: MedicationsStore
            let ledger: ResolvedDoseLedger
            let outbox: OutboxQueue
            let undo: UndoCoordinator
            let files: [URL]

            func cleanUp() {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }

        private func makeRig(_ session: MockURLProtocolSession) throws -> Rig {
            let keychain = InMemoryKeychain()
            try? keychain.setString("token", forKey: KeychainKey.authToken)
            let environment = AppEnvironment(baseURL: session.baseURL, bundleID: "dev.healthlog.app", appVersion: "1.7.0", buildNumber: "1")
            let api = APIClient(environment: environment, keychain: keychain, sessionConfiguration: session.configuration)
            let outbox = try OutboxQueue(inMemory: true)
            let undo = UndoCoordinator()
            let store = MedicationsStore(
                repo: MedicationsRepository(api: api, outbox: outbox, capabilitySuite: MedicationsRepository.checksDeletes),
                undoCoordinator: undo
            )
            let temporary = FileManager.default.temporaryDirectory
            let ledgerURL = temporary.appendingPathComponent("ledger-\(UUID().uuidString).json")
            let logURL = temporary.appendingPathComponent("takes-\(UUID().uuidString).json")
            let ledger = ResolvedDoseLedger(url: ledgerURL)
            store.resolvedDoseLedger = ledger
            store.externalTakeLog = ExternalTakeLog(url: logURL)
            return Rig(store: store, ledger: ledger, outbox: outbox, undo: undo, files: [ledgerURL, logURL])
        }

        private nonisolated static func ok(_ request: URLRequest) -> (HTTPURLResponse, Data?) {
            (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                Data(#"{"data":null}"#.utf8)
            )
        }

        private func expectOpenEverywhere(_ rig: Rig, _ comment: Comment) {
            #expect(!rig.store.todayIntakes.contains { $0.medicationId == Self.medicationID && $0.status == .taken }, comment)
            #expect(rig.ledger.read().isEmpty, comment)
            #expect(
                rig.ledger.read().resolvedTaken(medicationId: Self.medicationID, slotAt: Self.slot) == nil,
                "the Live Activity and the widget read the ledger and must find the slot open"
            )
        }

        // MARK: 1. Deleted from "All entries"

        @Test("deleted from All entries: the server row, the optimistic row and every ledger entry of the slot go")
        func deletedFromAllEntries() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            session.install { Self.ok($0) }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            rig.ledger.record(Self.ownEntry())
            rig.store._testForceSet(todayIntakes: [Self.serverRow(), Self.shadow()])

            let outcome = await rig.store.deleteIntake(
                medicationId: Self.medicationID,
                eventId: Self.eventID,
                seen: .versionTwo,
                slotAt: Self.slot
            )

            #expect(outcome == .success)
            expectOpenEverywhere(rig, "delete from All entries")
        }

        // MARK: 2. Undo of an external take

        @Test(
            "undo of a take from a notification, the widget or a Live Activity: the ledger entry goes with it, so no read folds the dose back"
        )
        func undoOfExternalTake() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            nonisolated(unsafe) var deletes: [String] = []
            session.install { request in
                if request.httpMethod == "DELETE" { deletes.append(request.url?.path ?? "") }
                return Self.ok(request)
            }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            // The extension took the dose a moment ago: its row is on today's
            // list, its ledger entry is seconds old (inside the flight margin).
            rig.ledger.record(Self.ownEntry())
            rig.store.externalTakeLog.record(
                medicationId: Self.medicationID,
                scheduledFor: Self.slot,
                source: .liveActivity,
                binding: ExternalTakeLog.Binding(rowID: Self.eventID, idempotencyKey: Self.writeKey)
            )
            rig.store._testForceSet(todayIntakes: [Self.serverRow()])
            var changes = 0
            rig.store.onIntakesDidChange = { changes += 1 }

            rig.store.offerUndoForExternalTake()
            #expect(rig.undo.current != nil, "the undo is offered")
            await rig.undo.performUndo()

            #expect(deletes == ["/api/medications/\(Self.medicationID)/intake/\(Self.eventID)"])
            expectOpenEverywhere(rig, "undo of an external take")
            #expect(changes >= 1, "badge, widget, Live Activity and reminders are told")
            // What the next read would fold into an open row: nothing.
            let cutoff = MedicationsStore.ledgerCutoff(freshAt: .now)
            #expect(rig.ledger.entries(recordedAfter: cutoff).isEmpty, "nothing left that a read inside the flight margin folds back")
        }

        @Test("undo of an external take whose ledger entry sits on the server's slot, away from the row's planned time: found by its key")
        func undoOfExternalTakeOnAnotherSlot() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            session.install { Self.ok($0) }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            rig.ledger.record(Self.ownEntry(slot: Self.slot.addingTimeInterval(45 * 60)))
            rig.store.externalTakeLog.record(
                medicationId: Self.medicationID,
                scheduledFor: Self.slot,
                source: .notification,
                binding: ExternalTakeLog.Binding(rowID: Self.eventID, idempotencyKey: Self.writeKey)
            )
            rig.store._testForceSet(todayIntakes: [Self.serverRow()])

            rig.store.offerUndoForExternalTake()
            await rig.undo.performUndo()

            #expect(rig.ledger.read().isEmpty)
        }

        // MARK: 3. Undo of an own mark

        @Test("undo of the own mark: the slot's ledger entries go whatever their key, not only the mark's own")
        func undoOfOwnMark() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            nonisolated(unsafe) var deletes = 0
            session.install { request in
                if request.httpMethod == "DELETE" { deletes += 1 }
                // The read after the undo may be in before the checks below: it
                // needs an answer of its own, or its error stands for the undo's.
                return request.httpMethod == "GET" ? (Self.ok(request).0, Data(#"{"data":[]}"#.utf8)) : Self.ok(request)
            }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            // The push that confirmed the take replaced the mark's own entry
            // of the slot: the ledger holds the take under no write key.
            rig.ledger.record(Self.ownEntry())
            rig.ledger.record(Self.pushedEntry())
            #expect(rig.ledger.read().map(\.writeKey) == [nil])
            rig.store._testForceSet(todayIntakes: [Self.shadow()])
            var changes = 0
            rig.store.onIntakesDidChange = { changes += 1 }

            await rig.store.undoIntakeMark(MedicationsStore.IntakeMarkUndo(
                kind: .synthesized(
                    medicationId: Self.medicationID,
                    scheduledAt: Self.slot,
                    intakeId: Self.shadowID,
                    serverEventID: Self.eventID,
                    queuedOperationID: nil
                ),
                medicationId: Self.medicationID,
                mark: UnansweredIntake(
                    medicationId: Self.medicationID, writeKey: Self.writeKey, rowId: Self.eventID, slotAt: Self.slot,
                    takenAt: Self.takenAt, isAnswered: true
                )
            ))

            #expect(deletes == 1)
            #expect(rig.store.error == nil)
            expectOpenEverywhere(rig, "undo of an own mark")
            #expect(changes >= 1)
        }

        @Test("undo of the own mark reads today again, like the delete does")
        func undoOfOwnMarkReadsToday() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            nonisolated(unsafe) var reads = 0
            session.install { request in
                if request.httpMethod == "GET", request.url?.path == "/api/medications/intake" { reads += 1 }
                return Self.ok(request)
            }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            rig.store._testForceSet(todayIntakes: [Self.shadow()])

            await rig.store.undoIntakeMark(MedicationsStore.IntakeMarkUndo(
                kind: .synthesized(
                    medicationId: Self.medicationID,
                    scheduledAt: Self.slot,
                    intakeId: Self.shadowID,
                    serverEventID: Self.eventID,
                    queuedOperationID: nil
                ),
                medicationId: Self.medicationID,
                mark: UnansweredIntake(
                    medicationId: Self.medicationID, writeKey: Self.writeKey, rowId: Self.eventID, slotAt: Self.slot,
                    takenAt: Self.takenAt, isAnswered: true
                )
            ))
            // The read runs as its own task on the main actor.
            for _ in 0 ..< 200 where reads == 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(reads >= 1, "the server's answer stands at once, not after the next foreground")
        }

        // MARK: 4. Deleted while offline

        @Test(
            "a delete that goes to the outbox takes the row and the ledger entry at once, and reads nothing that would bring the take back"
        )
        func deleteQueuedOffline() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            nonisolated(unsafe) var reads = 0
            session.install { request in
                if request.httpMethod == "GET", request.url?.path == "/api/medications/intake" { reads += 1 }
                throw URLError(.notConnectedToInternet)
            }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            rig.ledger.record(Self.ownEntry())
            rig.store._testForceSet(todayIntakes: [Self.serverRow(), Self.shadow()])
            var changes = 0
            rig.store.onIntakesDidChange = { changes += 1 }

            let outcome = await rig.store.deleteIntake(
                medicationId: Self.medicationID,
                eventId: Self.eventID,
                seen: .versionTwo,
                slotAt: Self.slot
            )

            #expect(outcome == .queued)
            #expect(await rig.outbox.snapshot.map(\.kind) == [.deleteIntake], "the delete waits for the network")
            expectOpenEverywhere(rig, "queued delete")
            #expect(changes >= 1)
            #expect(await stays(for: .milliseconds(150)) { reads == 0 }, "the server still holds the take until the outbox has delivered")
        }

        @Test("a delete the server refuses changes nothing")
        func refusedDeleteKeepsEverything() async throws {
            let session = MockURLProtocolSession()
            defer { session.invalidate() }
            session.install { request in
                (
                    HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!,
                    Data(#"{"data":null,"error":{"code":"forbidden","message":"no"}}"#.utf8)
                )
            }
            let rig = try makeRig(session)
            defer { rig.cleanUp() }
            rig.ledger.record(Self.ownEntry())
            rig.store._testForceSet(todayIntakes: [Self.serverRow()])

            let outcome = await rig.store.deleteIntake(
                medicationId: Self.medicationID,
                eventId: Self.eventID,
                seen: .versionTwo,
                slotAt: Self.slot
            )

            #expect(!outcome.didLand)
            #expect(rig.store.todayIntakes.map(\.id) == [Self.eventID])
            #expect(rig.ledger.read().count == 1)
        }

        // MARK: The ending's parts

        @Test("the slot of a take: the one named, else the slot of the row that holds it (the server's slotInstant first)")
        func slotOfATake() {
            typealias TakenBack = MedicationsStore.IntakeTakenBack
            let named = TakenBack(medicationId: Self.medicationID, slotAt: Self.slot, eventId: "unknown")
            #expect(MedicationsStore.slot(of: named, in: []) == Self.slot)
            let byRow = TakenBack(medicationId: Self.medicationID, eventId: Self.eventID)
            #expect(MedicationsStore.slot(of: byRow, in: [Self.serverRow()]) == Self.slot)
            let instant = Self.slot.addingTimeInterval(-3600)
            let pinned = MedicationIntake(
                id: Self.eventID,
                medicationId: Self.medicationID,
                scheduledAt: Self.slot,
                status: .taken,
                doseState: ServerDoseState(state: "taken", slotInstant: instant)
            )
            #expect(MedicationsStore.slot(of: byRow, in: [pinned]) == instant)
            let byShadow = TakenBack(medicationId: Self.medicationID, optimisticRowId: Self.shadowID)
            #expect(MedicationsStore.slot(of: byShadow, in: [Self.shadow()]) == Self.slot)
            #expect(MedicationsStore.slot(of: byRow, in: []) == nil)
        }

        @Test(
            "the rows that go: the server row, the optimistic row of the mark and the slot's optimistic takes, nothing of another slot or medication"
        )
        func rowsThatGo() {
            let other = MedicationIntake(id: "evt-other", medicationId: "med-d", scheduledAt: Self.slot, status: .taken)
            let earlier = MedicationIntake(
                id: MedicationIntake.synthesizedPlaceholderID(
                    medicationId: Self.medicationID,
                    scheduledAt: Self.slot.addingTimeInterval(-12 * 3600)
                ),
                medicationId: Self.medicationID,
                scheduledAt: Self.slot.addingTimeInterval(-12 * 3600),
                status: .taken
            )
            let rows = [Self.serverRow(), Self.shadow(), other, earlier]
            let takenBack = MedicationsStore.IntakeTakenBack(medicationId: Self.medicationID, eventId: Self.eventID)
            #expect(MedicationsStore.rowsSettled(by: takenBack, slotAt: Self.slot, in: rows) == [Self.eventID, Self.shadowID])
            let onlyShadow = MedicationsStore.IntakeTakenBack(medicationId: Self.medicationID, optimisticRowId: Self.shadowID)
            #expect(MedicationsStore.rowsSettled(by: onlyShadow, slotAt: nil, in: rows) == [Self.shadowID])
        }

        @Test("the ledger forgets a slot whoever wrote the entry, and keeps other slots, other medications and a reopening")
        func ledgerForgetsSlot() {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            let ledger = ResolvedDoseLedger(url: url)
            let otherSlot = Self.slot.addingTimeInterval(12 * 3600)
            ledger.record(ResolvedDose(medicationId: Self.medicationID, slotAt: otherSlot, source: "IOS", outcome: .taken))
            ledger.record(ResolvedDose(medicationId: "med-d", slotAt: Self.slot, source: "WEB", outcome: .skipped))
            ledger.record(Self.pushedEntry())

            ledger.forgetSlot(medicationId: Self.medicationID, slotAt: Self.slot.addingTimeInterval(60))

            #expect(ledger.read().map(\.medicationId).sorted() == [Self.medicationID, "med-d"].sorted())
            #expect(ledger.read().contains { $0.medicationId == Self.medicationID && $0.slotAt == otherSlot })
            #expect(!ledger.contains(medicationId: Self.medicationID, slotAt: Self.slot))
        }
    }

#endif
