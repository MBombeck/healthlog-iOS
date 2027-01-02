#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import SwiftData
    import Synchronization
    import Testing

    /// **One medication is not the list.** A medication created, edited, paused,
    /// ended or restored while the list was never read stood alone in memory and
    /// in the stored row. Every planner takes a list for the whole plan, so the
    /// reminders of all other medications were taken back, at once and again
    /// after each start without a network.
    @Suite("A change beside a medication list nobody has read", .serialized)
    @MainActor
    struct UnreadMedicationListTests {
        enum Change: CaseIterable {
            case create, edit, pause, restore, reactivate, end
        }

        private func make(_ change: Change, in store: MedicationsStore) async -> MedicationsStore.WriteOutcome {
            let outcome = switch change {
            case .create: await store.create(.init(name: "New", dose: "1 mg", schedules: []))
            case .edit: await store.update(id: "m2", patch: .init(name: "Edited"))
            case .pause: await store.pauseMedication(id: "m2")
            case .restore: await store.unarchive(id: "m2")
            case .reactivate: await store.reactivateMedication(id: "m2")
            case .end: await store.endMedication(id: "m2")
            }
            await store.contract.listRead?.value
            return outcome
        }

        @Test("the list cannot be read: no planner hears of a list with one medication", arguments: Change.allCases)
        func listFails(_ change: Change) async throws {
            let phone = try ListPhone()
            phone.server.listFails = true
            let first = try phone.start()
            await first.store.load()
            #expect(await make(change, in: first.store) == .success)
            #expect(first.plans.isEmpty, "\(first.plans)")
            #expect(!first.store.mayReplacePlans)
            #expect(first.store.medications.map(\.id).contains("m2"), "the person still sees it")

            phone.server.isOffline = true
            let second = try phone.start()
            await second.store.topUpRemindersFromCache()
            await second.store.load()
            #expect(second.plans.isEmpty, "\(second.plans)")

            phone.server.isOffline = false
            phone.server.listFails = false
            let third = try phone.start()
            await third.store.load()
            #expect(
                third.plans.last?.sorted() == ["m1", "m2"],
                "the changed one is reminded of too; no single row keeps the server from being asked"
            )
        }

        @Test("the list answers after the change: every planner gets all of it", arguments: Change.allCases)
        func listAnswers(_ change: Change) async throws {
            let phone = try ListPhone()
            let first = try phone.start()
            #expect(await make(change, in: first.store) == .success)
            #expect(first.plans.last?.sorted() == ["m1", "m2"])
            #expect(first.plans.allSatisfy { $0.count == 2 }, "\(first.plans)")
            await first.swr.drainPendingWrites()

            phone.server.isOffline = true
            let second = try phone.start()
            await second.store.load()
            #expect(second.plans.last?.sorted() == ["m1", "m2"])
        }

        @Test("a slow list, asked before the change and answering after it", arguments: Change.allCases)
        func listIsSlow(_ change: Change) async throws {
            let phone = try ListPhone()
            phone.server.listIsHeld = true
            let first = try phone.start()
            async let opening: Void = first.store.load()
            while phone.server.listAsked == 0 {
                await Task.yield()
            }
            async let outcome = make(change, in: first.store)
            while phone.server.changes == 0 {
                await Task.yield()
            }
            for _ in 0 ..< 10 {
                try await Task.sleep(for: .milliseconds(5))
                #expect(first.plans.isEmpty)
            }
            phone.server.listIsHeld = false
            _ = await (opening, outcome)
            #expect(first.plans.last?.sorted() == ["m1", "m2"])
            #expect(first.plans.allSatisfy { $0.count == 2 }, "\(first.plans)")
            await first.swr.drainPendingWrites()

            phone.server.isOffline = true
            let second = try phone.start()
            await second.store.load()
            #expect(second.plans.last?.sorted() == ["m1", "m2"])
        }

        @Test("the first medication of an account whose empty list the server gave is planned at once")
        func firstOfAll() async throws {
            let phone = try ListPhone()
            phone.server.isEmpty = true
            let app = try phone.start()
            await app.store.load()
            await app.swr.drainPendingWrites()
            _ = await make(.create, in: app.store)
            #expect(app.plans.last == ["m2"])
            phone.server.isOffline = true
            let second = try phone.start()
            await second.store.load()
            #expect(second.plans.last == ["m2"])
        }

        @Test("a list from an earlier start is the ground the change is made on", arguments: Change.allCases)
        func storedList(_ change: Change) async throws {
            let phone = try ListPhone()
            let first = try phone.start()
            await first.store.load()
            await first.swr.drainPendingWrites()

            phone.server.listFails = true
            let second = try phone.start()
            #expect(await make(change, in: second.store) == .success)
            #expect(second.plans.allSatisfy { $0.sorted() == ["m1", "m2"] }, "\(second.plans)")

            phone.server.isOffline = true
            let third = try phone.start()
            await third.store.load()
            #expect(third.plans.last?.sorted() == ["m1", "m2"])
        }

        // MARK: The empty list

        @Test("an empty list the server gave clears every plan, at once and after a start without a network")
        func confirmedEmpty() async throws {
            let phone = try ListPhone()
            phone.server.isEmpty = true
            let first = try phone.start()
            await first.store.load()
            await first.swr.drainPendingWrites()
            #expect(first.plans.last == [])

            phone.server.isOffline = true
            let second = try phone.start()
            #expect(await second.store.topUpRemindersFromCache())
            #expect(second.plans.last == [])
        }

        @Test("no change stores an empty list the server never gave")
        func neverStoresEmpty() async throws {
            let phone = try ListPhone()
            phone.server.listFails = true
            let app = try phone.start()
            _ = await app.store.archive(id: "m2")
            _ = await app.store.endMedication(id: "m2")
            _ = await make(.create, in: app.store)
            #expect(await app.swr.peek(.medicationsList, as: [Medication].self) == nil)
        }
    }

    // MARK: - The planners that run on every dose change

    @MainActor
    @Suite("Critical alarms and relay follow-ups wait for the medication list", .serialized)
    struct UnreadListPlannerTests {
        /// The lists the critical alarms were planned from, in order. Wired as
        /// `wireCriticalAlarmIntakeSuspension` does.
        @MainActor
        private final class Alarms {
            private(set) var plans: [[String]] = []

            init(of store: MedicationsStore) {
                store.criticalAlarmEnabledProvider = { [weak self, weak store] in
                    self?.plans.append(store?.medications.map(\.id).sorted() ?? [])
                    return { _ in true }
                }
                store.onIntakesDidChange = { [weak store] in store?.reconcileCriticalAlarms() }
            }
        }

        @Test("today's doses arrive and the list fails: no alarm is called off, and the list plans them all")
        func listFails() async throws {
            let phone = try ListPhone()
            phone.server.listFails = true
            let app = try phone.start()
            let alarms = Alarms(of: app.store)
            await app.store.load()
            #expect(app.store.freshTodayIntakesDeliveries > 0)
            #expect(alarms.plans.isEmpty, "\(alarms.plans)")

            phone.server.listFails = false
            await app.store.load(force: true)
            #expect(alarms.plans.last == ["m1", "m2"])
            #expect(alarms.plans.allSatisfy { $0.count == 2 }, "\(alarms.plans)")
        }

        @Test("today's doses arrive before a slow list: no alarm is called off meanwhile")
        func listIsSlow() async throws {
            let phone = try ListPhone()
            phone.server.listIsHeld = true
            let app = try phone.start()
            let alarms = Alarms(of: app.store)
            async let opening: Void = app.store.load()
            while app.store.freshTodayIntakesDeliveries == 0 {
                await Task.yield()
            }
            #expect(alarms.plans.isEmpty, "\(alarms.plans)")
            phone.server.listIsHeld = false
            await opening
            #expect(alarms.plans.last == ["m1", "m2"])
        }

        @Test("an empty list the server gave calls every alarm off")
        func confirmedEmpty() async throws {
            let phone = try ListPhone()
            phone.server.isEmpty = true
            let app = try phone.start()
            let alarms = Alarms(of: app.store)
            await app.store.load()
            #expect(alarms.plans.last == [])
        }

        @Test("a device that does not plan, or has the module off, calls them off without a list")
        func doesNotPlan() async throws {
            let phone = try ListPhone()
            phone.server.listFails = true
            let app = try phone.start()
            let alarms = Alarms(of: app.store)
            app.store.localPlanningGate = { false }
            await app.store.load()
            #expect(alarms.plans.last == [])
        }

        @Test("signing out calls them off, with and without a list", arguments: [true, false])
        func signOut(listFails: Bool) async throws {
            let phone = try ListPhone()
            phone.server.listFails = listFails
            let app = try phone.start()
            await app.store.load()
            let alarms = Alarms(of: app.store)
            app.store.clearOnLogout()
            #expect(alarms.plans == [[]])
        }

        /// The follow-ups are planned inside a wiring that needs the system's
        /// notification center, so the guard is read, not run.
        @Test("the relay follow-ups are replaced only from a list somebody has read")
        func relayFollowUps() throws {
            let app = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "HealthLog/Stores/AppContainer+PushRelay.swift")
            let source = try String(contentsOf: app, encoding: .utf8)
            let wiring = try #require(source.components(separatedBy: "func wireRelayFollowUps()").last)
            let beforePlan = try #require(wiring.components(separatedBy: "RelayFollowUps.plan(").first)
            #expect(beforePlan.contains("guard mode == .none || medicationsStore.mayReplacePlans else { return }"))
        }
    }

    // MARK: - The phone

    @MainActor
    private final class ListApp {
        let store: MedicationsStore
        let swr: SWRCoordinator
        /// Every list handed to the planners, in order.
        private(set) var plans: [[String]] = []

        init(store: MedicationsStore, swr: SWRCoordinator) {
            self.store = store
            self.swr = swr
            store.onMedicationsDidChange = { [weak self] in self?.plans.append($0.map(\.id)) }
        }
    }

    @MainActor
    private struct ListPhone {
        let server = ListServer()
        private let file: URL
        private let outbox: OutboxQueue

        init() throws {
            // Not deleted at the end: the test's container is still open on it.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("list-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appendingPathComponent("cache.sqlite")
            outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "account-a" }, currentAuthTokenProvider: { "token" })
        }

        func start() throws -> ListApp {
            let schema = Schema(versionedSchema: CacheSchemaV1.self)
            let onDisk = ModelConfiguration("list", schema: schema, url: file, allowsSave: true, cloudKitDatabase: .none)
            let swr = try SWRCoordinator(
                cache: SWRCache(modelContainer: ModelContainer(for: schema, configurations: [onDisk])), reachability: server
            )
            let ledger = ResolvedDoseLedger(url: nil)
            let store = MedicationsStore(
                repo: MedicationsRepository(api: server, outbox: outbox, swr: swr, ownDoseLedger: ledger), swr: swr
            )
            store.resolvedDoseLedger = ledger
            store.externalTakeLog = ExternalTakeLog(url: nil)
            store.derivedIntakeSynthesisEnabledProvider = { false }
            return ListApp(store: store, swr: swr)
        }
    }

    /// The account has `m1` and, from the moment of the change at the latest, `m2`.
    private final class ListServer: APIClientProtocol, ReachabilityProviding, @unchecked Sendable {
        private struct State {
            var isOffline = false
            var listFails = false
            var isEmpty = false
            var listIsHeld = false
            var listAsked = 0
            var changes = 0
        }

        private let state = Mutex(State())

        var isOffline: Bool {
            get { state.withLock(\.isOffline) }
            set { state.withLock { $0.isOffline = newValue } }
        }

        var listFails: Bool {
            get { state.withLock(\.listFails) }
            set { state.withLock { $0.listFails = newValue } }
        }

        var isEmpty: Bool {
            get { state.withLock(\.isEmpty) }
            set { state.withLock { $0.isEmpty = newValue } }
        }

        var listIsHeld: Bool {
            get { state.withLock(\.listIsHeld) }
            set { state.withLock { $0.listIsHeld = newValue } }
        }

        var listAsked: Int {
            state.withLock(\.listAsked)
        }

        var changes: Int {
            state.withLock(\.changes)
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.finish() } }
        }

        func isCurrentlyOnline() async -> Bool {
            !isOffline
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            if isOffline { throw HLError.offline }
            let changed = #"{"id":"m2","name":"Changed","dose":"1 mg"}"#
            let body: String
            if request.method != .get {
                body = changed
                state.withLock { $0.changes += 1 }
            } else if request.path == "/api/medications" {
                state.withLock { $0.listAsked += 1 }
                while listIsHeld {
                    try await Task.sleep(for: .milliseconds(5))
                }
                if listFails { throw HLError.server(status: 500, code: nil, message: "") }
                body = isEmpty ? "[]" : #"[{"id":"m1","name":"Lisinopril","dose":"5 mg"},\#(changed)]"#
            } else {
                if T.self == [MedicationIntake].self, let none = [MedicationIntake]() as? T { return none }
                body = "[]"
            }
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(body.utf8))
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            if isOffline { throw HLError.offline }
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.offline
        }
    }

#endif
