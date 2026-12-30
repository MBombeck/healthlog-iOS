#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **Undo means the exact state before**, on screen and on the server:
    /// status, time, amount and injection site, for every mark of a dose.
    @Suite("Undo of a mark restores the dose", .serialized)
    @MainActor
    struct MarkUndoRestoresStateTests {
        private nonisolated static let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 - 3600)
        private nonisolated static let takenAt = slot.addingTimeInterval(300)
        private nonisolated static let until = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 + 1200).rounded())

        @MainActor
        private struct Rig {
            let server = IntakeServer()
            let store: MedicationsStore
            let outbox: OutboxQueue
            let replay: OutboxReplayService
            let undo: UndoCoordinator
            let files: [URL]

            /// `is151` false: a server that keeps no key and checks no edit.
            init(before: IntakeStatus, is151: Bool = true) async throws {
                server.state.withLock {
                    $0.is151 = is151
                    $0.rows = [.init(
                        id: "row-1", slot: slot, takenAt: before == .taken ? takenAt : nil, skipped: before == .skipped,
                        amount: before == .taken ? "half" : nil, site: before == .taken ? "THIGH_LEFT" : nil,
                        via: before == .taken ? "WEB" : nil
                    )]
                    $0.snoozedUntil = before == .snoozed ? until : nil
                }
                outbox = try OutboxQueue(inMemory: true)
                let suite = "tests.mark-undo.\(is151)"
                let open: Set<MedicationCapability> = [.undoPrecondition, .bulkAlreadyTaken]
                MedicationCapabilities.record(
                    is151 ? open.union([.statusAlreadyTaken, .editPrecondition]) : open, defaults: UserDefaults(suiteName: suite)
                )
                let repo = MedicationsRepository(api: server, outbox: outbox, capabilitySuite: suite)
                undo = UndoCoordinator()
                store = MedicationsStore(repo: repo, undoCoordinator: undo)
                store.contract.capabilityDefaults = UserDefaults(suiteName: suite)
                replay = OutboxReplayService(
                    outbox: outbox,
                    measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
                    moodRepo: MoodRepository(api: server, outbox: outbox),
                    medicationsRepo: repo,
                    currentUserProvider: { nil }
                )
                files = ["ledger", "takes"]
                    .map { FileManager.default.temporaryDirectory.appendingPathComponent("\($0)-\(UUID().uuidString).json") }
                store.resolvedDoseLedger = ResolvedDoseLedger(url: files[0])
                store.externalTakeLog = ExternalTakeLog(url: files[1])
                try await store._testForceSet(todayIntakes: repo.todayIntakes())
            }

            func cleanUp() {
                for file in files {
                    try? FileManager.default.removeItem(at: file)
                }
            }

            func expectAsBefore(_ before: IntakeStatus) throws {
                let row = try #require(server.row)
                #expect(row.id == "row-1")
                #expect(row.slot == slot)
                #expect(row.skipped == (before == .skipped))
                #expect(row.takenAt == (before == .taken ? takenAt : nil))
                #expect(row.amount == (before == .taken ? "half" : nil))
                #expect(row.site == (before == .taken ? "THIGH_LEFT" : nil))
                #expect(server.state.withLock { $0.snoozedUntil } == (before == .snoozed ? until : nil))
            }
        }

        enum Way: CaseIterable {
            case online, olderServer, neverSent, answerLost

            var isAnswered: Bool {
                self == .online || self == .olderServer
            }
        }

        @Test("every change of a dose that already said something, and back", arguments: [
            (IntakeStatus.taken, IntakeStatus.skipped), (.skipped, .taken), (.snoozed, .taken), (.snoozed, .skipped)
        ], Way.allCases)
        func thereAndBack(change: (before: IntakeStatus, mark: IntakeStatus), way: Way) async throws {
            let rig = try await Rig(before: change.before, is151: way != .olderServer)
            defer { rig.cleanUp() }
            let shown = try #require(rig.store.todayIntakes.first)
            switch way {
            case .online, .olderServer: break
            case .neverSent: rig.server.set(down: .offline)
            case .answerLost: rig.server.set(answerLost: .network(.timeout))
            }
            let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(
                intakeId: "row-1", status: change.mark, injectionSite: change.mark == .taken ? .abdomenLeftUpper : nil
            )
            #expect(outcome == (way.isAnswered ? .success : .queued))
            if way == .answerLost { rig.server.set(down: .offline) }

            try await rig.store.undoIntakeMark(#require(undo))

            let after = try #require(rig.store.todayIntakes.first)
            #expect(after.status == shown.status)
            #expect(after.takenAt == shown.takenAt)
            #expect(after.snoozedUntil == shown.snoozedUntil)
            rig.server.set()
            await rig.replay.runOnce()
            try rig.expectAsBefore(change.before)
            #expect(await rig.outbox.snapshot.isEmpty)
        }

        @Test("\"later\" and back: the reminder comes when it would have", arguments: [IntakeStatus.pending, .snoozed])
        func laterAndBack(before: IntakeStatus) async throws {
            let rig = try await Rig(before: before)
            defer { rig.cleanUp() }
            let (_, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .snoozed)
            try await rig.store.undoIntakeMark(#require(undo))
            #expect(rig.server.row?.id == "row-1", "an open dose is not deleted for it")
            let snooze = rig.server.state.withLock { $0.snoozedUntil }
            if before == .snoozed {
                #expect(snooze == Self.until)
            } else {
                #expect(try #require(snooze) <= .now, "the snooze is over")
            }
        }

        @Test("a take from the wrist on a snoozed dose, undone on the phone")
        func wrist() async throws {
            let rig = try await Rig(before: .snoozed)
            defer { rig.cleanUp() }
            let result = await AppContainer.markWatchIntakeReturningUndo(intakeId: "row-1", status: .taken, at: .now, in: rig.store)
            let undo = try #require(result.undo)
            rig.store.externalTakeLog.record(
                medicationId: "med-1", scheduledFor: Self.slot, source: .watch,
                binding: AppContainer.externalTakeBinding(for: undo), mark: undo.mark
            )
            rig.store.offerUndoForExternalTake()
            await rig.undo.performUndo()
            try rig.expectAsBefore(.snoozed)
        }

        /// The review of 1.7.3: the take was noted by its row alone, the undo
        /// read version and key off the row, and both matched.
        @Test("the wrist's take waited, someone else took the dose first or after: the phone never takes theirs back", arguments: [
            true, false
        ], [true, false])
        func wristForeign(is151: Bool, landed: Bool) async throws {
            let rig = try await Rig(before: .pending, is151: is151)
            defer { rig.cleanUp() }
            if landed { rig.server.set(answerLost: .network(.timeout)) } else { rig.server.set(down: .offline) }
            let result = await AppContainer.markWatchIntakeReturningUndo(intakeId: "row-1", status: .taken, at: .now, in: rig.store)
            let undo = try #require(result.undo)
            #expect(result.outcome == .queued)
            rig.store.externalTakeLog.record(
                medicationId: "med-1", scheduledFor: Self.slot, source: .watch,
                binding: AppContainer.externalTakeBinding(for: undo), mark: undo.mark
            )
            rig.server.set()
            await rig.replay.runOnce()
            rig.server.change("row-1") {
                $0.takenAt = Self.takenAt
                $0.skipped = false
                $0.key = "telegram"
            }
            try await rig.store._testForceSet(todayIntakes: rig.store.repo.todayIntakes())

            rig.store.offerUndoForExternalTake()
            await rig.undo.performUndo()
            await rig.replay.runOnce()
            #expect(rig.server.taken == [Self.takenAt])
        }

        @Test("a wrist take an older build noted by its row alone is never offered")
        func wristOldEntry() async throws {
            let rig = try await Rig(before: .taken)
            defer { rig.cleanUp() }
            rig.store.externalTakeLog.record(
                medicationId: "med-1", scheduledFor: Self.slot, source: .watch, binding: .init(rowID: "row-1", idempotencyKey: nil)
            )
            rig.store.offerUndoForExternalTake()
            await rig.undo.performUndo()
            #expect(await rig.outbox.snapshot.isEmpty, "no undo was offered")
            #expect(rig.server.taken == [Self.takenAt])
            #expect(!rig.server.state.withLock { $0.requests }.contains { $0.hasPrefix("DELETE") })
        }

        /// The other review case: the banner still stands while the queue runs
        /// dry, and the dose gets someone else's take meanwhile.
        @Test("the card's undo after a lost answer, on a dose taken elsewhere since", arguments: [true, false])
        func cardForeign(is151: Bool) async throws {
            let rig = try await Rig(before: .pending, is151: is151)
            defer { rig.cleanUp() }
            rig.server.set(answerLost: .network(.timeout))
            let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)
            #expect(outcome == .queued)
            rig.server.set()
            await rig.replay.runOnce()
            rig.server.change("row-1") {
                $0.takenAt = Self.takenAt
                $0.key = "telegram"
            }
            try await rig.store.undoIntakeMark(#require(undo))
            await rig.replay.runOnce()
            #expect(rig.server.taken == [Self.takenAt])
        }

        @Test("taken, skipped, back to taken and skipped again, all before the undo is through", arguments: [true, false])
        func skippedOnceMore(isOnline: Bool) async throws {
            let rig = try await Rig(before: .taken)
            defer { rig.cleanUp() }
            let (_, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .skipped)
            if !isOnline { rig.server.set(down: .offline) }
            try await rig.store.undoIntakeMark(#require(undo))
            #expect(rig.store.todayIntakes.first?.status == .taken)
            _ = await rig.store.markIntakeQuick(intakeId: "row-1", status: .skipped)
            rig.server.set()
            await rig.replay.runOnce()
            await rig.replay.runOnce()
            #expect(rig.server.skipped == 1, "the last word counts")
            #expect(await rig.outbox.snapshot.isEmpty)
        }

        @Test("a taken dose changed to skipped, and someone else had changed it: theirs stays and is named", arguments: [true, false])
        func deliberateSkip(inHistory: Bool) async throws {
            let rig = try await Rig(before: .taken)
            defer { rig.cleanUp() }
            rig.server.state.withLock { $0.answersEveryRead = true }
            let shown = try #require(rig.store.todayIntakes.first)
            let theirs = Self.takenAt.addingTimeInterval(900)
            rig.server.change("row-1") { $0.takenAt = theirs }
            let outcome = if inHistory {
                await rig.store.markIntakeRetroactively(
                    medicationId: "med-1", eventId: "row-1", status: .skipped, scheduledAt: Self.slot, seen: SeenIntake(shown)
                )
            } else {
                await rig.store.markIntakeQuick(intakeId: "row-1", status: .skipped)
            }
            guard case let .failed(reason) = outcome else {
                Issue.record("\(outcome)")
                return
            }
            #expect(MedicationAlreadyTaken.isNotice(reason))
            #expect(rig.server.taken == [theirs])
            #expect(rig.store.todayIntakes.first?.status == .taken)
        }

        /// The key survives an edit, the version does not.
        @Test("a take from a widget or notification, edited since: the undo leaves the edit alone", arguments: [true, false])
        func editedSince(isEdited: Bool) async throws {
            let rig = try await Rig(before: .pending)
            defer { rig.cleanUp() }
            let key = IdempotencyKey()
            let receipt = try await rig.store.repo.recordFromReminderReturningReceipt(
                medicationId: "med-1", scheduledFor: Self.slot, status: .taken, idempotencyKey: key
            )
            #expect(receipt?.syncVersion != nil)
            rig.store.externalTakeLog.record(
                medicationId: "med-1", scheduledFor: Self.slot, source: .widget,
                binding: .forCommit(error: nil, receipt: receipt, idempotencyKey: key.raw)
            )
            if isEdited { rig.server.change("row-1") { $0.takenAt = Self.takenAt } }
            try await rig.store._testForceSet(todayIntakes: rig.store.repo.todayIntakes())
            rig.store.offerUndoForExternalTake()
            #expect(rig.undo.current != nil)
            await rig.undo.performUndo()
            #expect(rig.server.taken == (isEdited ? [Self.takenAt] : []))
        }

        @Test("the server refuses the undo of a card: its own row is shown, and the notice stands")
        func refusedShowsTheServer() async throws {
            let rig = try await Rig(before: .pending)
            defer { rig.cleanUp() }
            rig.server.state.withLock { $0.answersEveryRead = true }
            let (outcome, undo) = await rig.store.markIntakeQuickReturningUndo(intakeId: "row-1", status: .taken)
            #expect(outcome == .success)
            rig.server.change("row-1") {
                $0.takenAt = Self.takenAt
                $0.key = "telegram"
            }
            try await rig.store.undoIntakeMark(#require(undo))
            let shown = try #require(rig.store.todayIntakes.first)
            #expect(shown.status == .taken)
            #expect(shown.takenAt == Self.takenAt, "not only the own mark put back")
            #expect(rig.store.error == IntakeUndoPrecondition.changedSinceSeenNotice)
        }

        @Test("a deleted entry comes back with its amount and its site")
        func deletedEntry() async throws {
            let rig = try await Rig(before: .taken)
            defer { rig.cleanUp() }
            let event = PaginatedIntakeEvent(
                id: "row-1", takenAt: Self.takenAt, skipped: false, scheduledFor: Self.slot, injectionSite: "THIGH_LEFT", doseTaken: "half"
            )
            _ = await rig.store.deleteIntake(medicationId: "med-1", eventId: "row-1", seen: SeenIntake(event), slotAt: Self.slot)
            rig.store.offerUndoForDeletedIntake(event, medicationId: "med-1") {}
            await rig.undo.performUndo()
            let row = try #require(rig.server.row)
            #expect(row.takenAt == Self.takenAt)
            #expect(row.amount == "half")
            #expect(row.site == "THIGH_LEFT")
        }
    }

#endif
