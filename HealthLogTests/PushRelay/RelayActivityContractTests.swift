#if !SWIFT_PACKAGE && canImport(ActivityKit)
    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    // Device test 27.11. (build 330/331, production server): the relay started
    // an Activity for the 08:00 dose, the app never reported it (no token with
    // `relayStart` and `startId`), started its own for the same dose and
    // reported that one instead. The relay's updates and its end then reached
    // nothing. Four rules, one group of tests each: an Activity of the relay
    // is always reported, also by a process that was not alive when it started;
    // a token that came before the binding is reported again; no own Activity
    // beside the relay's, also on the first pass after launch; and a dose
    // recorded on this device ends every Activity of that dose.

    /// What "runs" in a test, in place of ActivityKit's list.
    @MainActor
    final class RelayLockscreenDouble {
        var running: [RelayDoseActivityObserver.Running] = []
        var ended: [(id: String, last: HealthLogDoseContentState?)] = []

        func attach(to observer: RelayDoseActivityObserver) {
            observer.runningActivities = { [unowned self] in running }
            observer.endRunning = { [unowned self] id, last in
                ended.append((id, last))
                running.removeAll { $0.id == id }
            }
        }
    }

    @Suite("Live Activity relay contract: report, one per dose, end on the device", .serialized)
    @MainActor
    struct RelayActivityContractTests {
        typealias Running = RelayDoseActivityObserver.Running
        typealias Start = RelayCapability.Device.LiveActivityStart
        typealias DoseKey = RelayDoseActivityAudit.DoseKey

        let base: PushRelayStoreTests
        /// The dose is due in half an hour (the audit reads the wall clock).
        let slot = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 60).rounded(.down) * 60 + 1800)
        let startA = "las-AAAAAAAAAAAAAAAAAAAAAA"
        let startB = "las-BBBBBBBBBBBBBBBBBBBBBB"
        let tokenA = Data(repeating: 0xA1, count: 32).relayHex
        let tokenB = Data(repeating: 0xB2, count: 32).relayHex

        init() throws {
            base = try PushRelayStoreTests()
        }

        var pending: HealthLogDoseContentState {
            HealthLogDoseContentState(status: .pending, countdownTarget: Int64(slot.timeIntervalSince1970))
        }

        func relayActivity(_ id: String, startId: String?, token: String?) -> Running {
            Running(id: id, state: pending, startId: startId, token: token)
        }

        /// A store with the relay and Live Activity updates on, as after
        /// yesterday's sessions.
        func consentedStore(reRegister: PushRelayStoreTests.Counter = .init()) async -> PushRelayStore {
            let store = await base.turnedOnStore()
            await store.setLiveActivityUpdates(true)
            _ = base.fields(store)
            store.reRegister = { reRegister.value += 1 }
            return store
        }

        func makeObserver(
            _ store: PushRelayStore,
            lockscreen: RelayLockscreenDouble,
            startIdFeature: Bool = true
        ) -> RelayDoseActivityObserver {
            let observer = RelayDoseActivityObserver(store: store, sightings: RelayDoseActivitySightings(defaults: base.defaults))
            observer.startIdFeature = { startIdFeature }
            lockscreen.attach(to: observer)
            return observer
        }

        /// `/me` once the relay holds the Live Activity consent: nothing but
        /// an unreported Activity is left to post for.
        var settled: RelayCapability {
            var capability = base.liveActivityOffered()
            capability.device?.liveActivityConsent = true
            return capability
        }

        func knowledge(_ medicationIds: [String]) -> RelayDoseActivityAudit.Knowledge {
            RelayDoseActivityAudit.Knowledge(doses: medicationIds.map {
                RelayDoseActivityAudit.Dose(medicationId: $0, slot: slot, dueAt: slot)
            })
        }

        func named(_ starts: [Start], in store: PushRelayStore) {
            var device = store.capability.device ?? .init()
            device.liveActivityStarts = starts
            store.capability.device = device
        }

        // MARK: 1. Reported, also after a cold start

        @Test("cold start: an Activity the relay started before the process lived is reported with relayStart and its start id")
        func coldStartReportsStartId() async throws {
            let posts = PushRelayStoreTests.Counter()
            let store = await consentedStore(reRegister: posts)
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            let observer = makeObserver(store, lockscreen: lockscreen)

            // The pass every launch, background refresh and silent push runs.
            await observer.endWhereDone()

            #expect(posts.value >= 1, "the registration is asked for")
            let body = base.fields(store)
            #expect(body.relayStartedActivities.map(\.token) == [tokenA])
            #expect(body.relayStartedActivities.first?.startId == startA)
            let json = try PushRelayStoreTests.encoded(fields: body)
            let entry = try #require((json["liveActivityTokens"] as? [[String: Any]])?.first)
            #expect(entry["relayStart"] as? Bool == true)
            #expect(entry["startId"] as? String == startA)
            #expect(lockscreen.ended.isEmpty, "the Activity stays")
            #expect(!store.relayActivityReportOwed, "the server took it")
        }

        @Test("a process that has not read /me cannot carry the report: it asks for the reading, and the reading posts")
        func backgroundLaunchReportsAfterReadingMe() async {
            _ = await consentedStore()
            // The next process: the same account and keys, no `/me` yet.
            let posts = PushRelayStoreTests.Counter()
            let cold = base.makeStore(reRegisterCount: posts)
            cold.liveActivityFeature = { true }
            #expect(cold.liveActivityUpdatesOn, "the consent outlives the process")
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            let observer = makeObserver(cold, lockscreen: lockscreen)

            await observer.endWhereDone()
            #expect(base.fields(cold).relayStartedActivities.isEmpty, "builds up to 332: this body was all the server got")
            #expect(cold.relayActivityReportOwed)
            #expect(cold.activityReport.readAskedAt != nil, "the report asks for /me")

            // `/me` answers.
            let before = posts.value
            await cold.apply(settled)
            #expect(posts.value == before + 1, "the reading posts what is owed")
            let body = base.fields(cold)
            #expect(body.relayStartedActivities.map(\.token) == [tokenA])
            #expect(body.relayStartedActivities.first?.startId == startA)
            #expect(!cold.relayActivityReportOwed)

            // Taken: the next reading posts nothing for it.
            let after = posts.value
            await cold.apply(settled)
            #expect(posts.value == after)
        }

        @Test("an owed report does not read /me more than once a minute")
        func owedReportReadsSparingly() async {
            _ = await consentedStore()
            let cold = base.makeStore()
            cold.relayStartedActivityTokens = [tokenA]
            await cold.reportRelayActivitiesIfOwed()
            let first = cold.activityReport.readAskedAt
            #expect(first != nil)
            base.clockBox.now.addTimeInterval(30)
            await cold.reportRelayActivitiesIfOwed()
            #expect(cold.activityReport.readAskedAt == first)
            base.clockBox.now.addTimeInterval(31)
            await cold.reportRelayActivitiesIfOwed()
            #expect(cold.activityReport.readAskedAt != first)
        }

        // MARK: 2. A token before the binding

        @Test("a token that comes before the binding is reported at once and again with its dose")
        func tokenBeforeBindingIsReportedAgain() async throws {
            let store = await consentedStore()
            let lockscreen = RelayLockscreenDouble()
            // Adopted before iOS issued the update token.
            lockscreen.running = [relayActivity("act-1", startId: startA, token: nil)]
            let observer = makeObserver(store, lockscreen: lockscreen)
            await observer.endWhereDone()
            #expect(base.fields(store).relayStartedActivities.isEmpty)

            // The token exists now; the stream stayed quiet. The pass reads it.
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            await observer.endWhereDone()
            let unnamed = try #require(base.fields(store).relayStartedActivities.first)
            #expect(unnamed.token == tokenA)
            #expect(unnamed.startId == startA, "the start id goes without waiting for the server's name")
            #expect(unnamed.medicationId == nil)

            // The server names the start.
            named([Start(startId: startA, medicationId: "lisinopril", slotInstant: slot)], in: store)
            await observer.applyStartedDose(nil)
            let bound = try #require(base.fields(store).relayStartedActivities.first)
            #expect(bound.startId == startA)
            #expect(bound.medicationId == "lisinopril")
            #expect(bound.slotInstant == slot)
            #expect(lockscreen.ended.isEmpty)
        }

        @Test("a token the server took without its start id is owed until it went with it")
        func startIdLearnedLaterIsOwed() {
            var report = RelayActivityReport()
            report.note(taken: [RelayStartedActivityToken(token: tokenA, proof: nil)], running: [tokenA])
            #expect(!report.owes(tokens: [tokenA], startIds: [:]))
            #expect(report.owes(tokens: [tokenA], startIds: [tokenA: startA]), "the features key opened after the first report")
            report.note(taken: [RelayStartedActivityToken(token: tokenA, startId: startA, proof: nil)], running: [tokenA])
            #expect(!report.owes(tokens: [tokenA], startIds: [tokenA: startA]))
            #expect(report.owes(tokens: [tokenA, tokenB], startIds: [tokenA: startA]), "a second Activity")
            report.note(taken: [], running: [])
            #expect(report.taken.isEmpty, "an ended Activity is forgotten")
        }

        // MARK: 3. One Activity per dose

        @Test("first pass after launch: the relay's Activity holds its dose before any pass ran, so the app starts none beside it")
        func noOwnActivityBesideRelayOnFirstStart() async {
            let store = await consentedStore()
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            let observer = makeObserver(store, lockscreen: lockscreen)
            observer.knowledge = { [self] in knowledge(["lisinopril"]) }
            let rows = [(planned: DoseKey(medicationId: "lisinopril", slot: slot), slot: slot)]

            // Builds up to 332 asked the last pass, and none has run yet.
            #expect(observer.heldDoses.isEmpty)
            // The start now enumerates first.
            let held = observer.holdsNow()
            #expect(held == [DoseKey(medicationId: "lisinopril", slot: slot)])
            #expect(RelayDoseActivityAudit.yieldsToRelay(.init(medicationId: "lisinopril", slot: slot), held: held, rows: rows))
            #expect(
                !RelayDoseActivityAudit.yieldsToRelay(.init(medicationId: "metformin", slot: slot), held: held, rows: rows),
                "another medication keeps its own Activity"
            )
            #expect(lockscreen.ended.isEmpty, "deciding ends nothing")
        }

        @Test("an own Activity that already runs ends when the relay's arrives, and the relay's stays")
        func ownYieldsWhenRelayArrives() async {
            let store = await consentedStore()
            let lockscreen = RelayLockscreenDouble()
            let observer = makeObserver(store, lockscreen: lockscreen)
            let dose = DoseKey(medicationId: "lisinopril", slot: slot)
            observer.knowledge = { [self] in
                var known = knowledge(["lisinopril"])
                known.appOwned = [dose]
                return known
            }
            var yields = 0
            observer.onRelayHolds = { yields += 1 }
            await observer.endWhereDone()
            #expect(yields == 0)

            // The push-to-start lands.
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            await observer.endWhereDone()
            #expect(yields == 1, "the app's own Activity of the dose is told to end")
            #expect(observer.heldDoses == [dose])
            #expect(lockscreen.ended.isEmpty, "the relay's Activity stays")
        }

        @Test("without consent nothing is held and the relay's Activity ends")
        func withoutConsentNothingHolds() async {
            let store = await consentedStore()
            await store.setLiveActivityUpdates(false)
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [relayActivity("act-1", startId: startA, token: tokenA)]
            let observer = makeObserver(store, lockscreen: lockscreen)
            observer.knowledge = { [self] in knowledge(["lisinopril"]) }
            #expect(observer.holdsNow().isEmpty)
            await observer.endWhereDone()
            for _ in 0 ..< 50 where lockscreen.ended.isEmpty {
                await Task.yield()
            }
            #expect(lockscreen.ended.map(\.id).contains("act-1"), "D1 (9) stays as it was")
            #expect(base.fields(store).relayStartedActivities.isEmpty)
        }

        // MARK: 4. A dose recorded on this device

        @Test("a take on this device ends the relay's Activity of that dose with the confirmation, and only that one")
        func takeEndsRelayActivityOfTheDose() async throws {
            let store = await consentedStore()
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [
                relayActivity("act-r", startId: startA, token: tokenA),
                relayActivity("act-m", startId: startB, token: tokenB)
            ]
            named([
                Start(startId: startA, medicationId: "lisinopril", slotInstant: slot),
                Start(startId: startB, medicationId: "metformin", slotInstant: slot)
            ], in: store)
            let observer = makeObserver(store, lockscreen: lockscreen)
            await observer.endWhereDone()
            #expect(Set(base.fields(store).relayStartedActivities.map(\.token)) == [tokenA, tokenB])

            // The write named the dose by its planned time and the server by its slot.
            await observer.endDose(medicationId: "lisinopril", slots: [slot, slot.addingTimeInterval(30)], taken: true)
            #expect(lockscreen.ended.map(\.id) == ["act-r"])
            let last = try #require(lockscreen.ended.first?.last)
            #expect(last.status == .taken)
            #expect(last.confirmed)
            #expect(lockscreen.running.map(\.id) == ["act-m"])

            // The pass that follows drops the ended Activity's token.
            await observer.endWhereDone()
            #expect(base.fields(store).relayStartedActivities.map(\.token) == [tokenB])
        }

        @Test("a skip ends the Activity at once, without a confirmation frame")
        func skipEndsWithoutConfirmation() async {
            let store = await consentedStore()
            let lockscreen = RelayLockscreenDouble()
            lockscreen.running = [relayActivity("act-r", startId: startA, token: tokenA)]
            named([Start(startId: startA, medicationId: "lisinopril", slotInstant: slot)], in: store)
            let observer = makeObserver(store, lockscreen: lockscreen)
            await observer.endWhereDone()
            await observer.endDose(medicationId: "lisinopril", slots: [slot], taken: false)
            #expect(lockscreen.ended.map(\.id) == ["act-r"])
            #expect(lockscreen.ended.first?.last == nil)
        }

        @Test("the Activities of a recorded dose are picked by medication and slot, the relay's and the app's own")
        func activitiesOfARecordedDose() {
            let lisinopril = DoseKey(medicationId: "lisinopril", slot: slot)
            let evening = DoseKey(medicationId: "lisinopril", slot: slot.addingTimeInterval(12 * 3600))
            let metformin = DoseKey(medicationId: "metformin", slot: slot)
            let shown: [String: [DoseKey]] = ["r1": [lisinopril], "r2": [evening], "r3": [metformin], "r4": [lisinopril, metformin]]
            #expect(RelayDoseActivityAudit.activities(showing: "lisinopril", slots: [slot], among: shown) == ["r1"])
            #expect(
                RelayDoseActivityAudit.activities(showing: "lisinopril", slots: [slot.addingTimeInterval(45)], among: shown) == ["r1"],
                "within the server's minute"
            )
            #expect(RelayDoseActivityAudit.activities(showing: "lisinopril", slots: [slot.addingTimeInterval(600)], among: shown).isEmpty)

            let own = [(id: "o1", dose: lisinopril), (id: "o2", dose: evening), (id: "o3", dose: metformin)]
            #expect(RelayDoseActivityAudit.ownActivities(showing: "lisinopril", slots: [slot], among: own) == ["o1"])
            #expect(
                RelayDoseActivityAudit.ownActivities(
                    showing: "lisinopril", slots: [slot.addingTimeInterval(-7200), slot], among: own
                ) == ["o1"],
                "the server's slot and the planned time both name the dose"
            )
        }

        @Test("what a write announces: every instant that names the dose, nothing for an extra dose")
        func announcedDose() {
            let canonical = slot.addingTimeInterval(-60)
            let landed = OwnDoseWrite.dose(medicationId: "m1", sent: slot, pin: nil, answered: .slot(canonical), skipped: false)
            #expect(landed == OwnDoseWrite.Dose(medicationId: "m1", slots: [canonical, slot], taken: true))
            let queued = OwnDoseWrite.dose(medicationId: "m1", sent: slot, pin: nil, answered: .unstated, skipped: false)
            #expect(queued?.slots == [slot])
            let skipped = OwnDoseWrite.dose(medicationId: "m1", sent: slot, pin: slot, answered: .unstated, skipped: true)
            #expect(skipped == OwnDoseWrite.Dose(medicationId: "m1", slots: [slot], taken: false))
            #expect(OwnDoseWrite.dose(medicationId: "m1", sent: slot, pin: nil, answered: .noSlot, skipped: false) == nil)
        }
    }

    // MARK: - Every surface's write reaches the one ending

    /// Answers every request with one JSON body, or throws.
    private final class OneAnswerAPI: APIClientProtocol, @unchecked Sendable {
        private let answer: Mutex<Result<String, HLError>>

        init(_ answer: Result<String, HLError>) {
            self.answer = Mutex(answer)
        }

        func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
            let answered = try answer.withLock { $0 }.get()
            let json = EmptyDoseHistory.isAsked(request.path) ? EmptyDoseHistory.json : answered
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }

        func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
            _ = try await send(request)
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.unknown("not stubbed")
        }
    }

    /// Collects the announcements of one medication while a test runs. The
    /// hook is one per process, so the app's own (the host's) is put back.
    @MainActor
    private final class Announcements {
        private(set) var doses: [OwnDoseWrite.Dose] = []
        private let previous = OwnDoseWrite.onRecorded

        init(medicationId: String) {
            OwnDoseWrite.onRecorded = { [weak self] dose in
                if dose.medicationId == medicationId { self?.doses.append(dose) }
            }
        }

        func restore() {
            OwnDoseWrite.onRecorded = previous
        }
    }

    @Suite("A dose recorded on this device is announced once, whichever surface wrote it", .serialized)
    @MainActor
    struct OwnDoseWriteAnnouncementTests {
        let slot = Date(timeIntervalSince1970: 1_795_762_800)
        let medicationId = "med-\(UUID().uuidString)"
        let ledgerURL = FileManager.default.temporaryDirectory.appendingPathComponent("own-dose-\(UUID().uuidString).json")

        static let bulkLanded = """
        {"processed":1,"inserted":1,"updated":0,"duplicates":0,"skipped":[],
         "entries":[{"index":0,"status":"inserted","id":"row-1","syncVersion":3}]}
        """

        func repository(_ answer: Result<String, HLError>) throws -> MedicationsRepository {
            try MedicationsRepository(
                api: OneAnswerAPI(answer), outbox: OutboxQueue(inMemory: true), ownDoseLedger: ResolvedDoseLedger(url: ledgerURL)
            )
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: ledgerURL)
            try? FileManager.default.removeItem(atPath: ledgerURL.path + ".lock")
        }

        /// The call the notification action, the widget, the control, Siri,
        /// the alarm and a placeholder row of the card all make.
        @Test("the bulk route: a landed take and a skip are announced with their slot")
        func bulkLanded() async throws {
            let heard = Announcements(medicationId: medicationId)
            defer { heard.restore()
                cleanUp()
            }
            let repo = try repository(.success(Self.bulkLanded))
            try await repo.recordFromReminder(medicationId: medicationId, scheduledFor: slot, status: .taken)
            #expect(heard.doses == [OwnDoseWrite.Dose(medicationId: medicationId, slots: [slot], taken: true)])
            // Another dose: a skip of the one just taken is refused.
            let next = slot.addingTimeInterval(3600)
            try await repo.recordFromReminder(medicationId: medicationId, scheduledFor: next, status: .skipped)
            #expect(heard.doses.last == OwnDoseWrite.Dose(medicationId: medicationId, slots: [next], taken: false))
        }

        @Test("a take that waits in the outbox is announced too: the dose is recorded on this device")
        func bulkQueued() async throws {
            let heard = Announcements(medicationId: medicationId)
            defer { heard.restore()
                cleanUp()
            }
            let repo = try repository(.failure(.offline))
            await #expect(throws: HLError.self) {
                try await repo.recordFromReminder(medicationId: medicationId, scheduledFor: slot, status: .taken)
            }
            #expect(heard.doses == [OwnDoseWrite.Dose(medicationId: medicationId, slots: [slot], taken: true)])
        }

        @Test("a refused take announces nothing: the Activity stays")
        func bulkRefused() async throws {
            let heard = Announcements(medicationId: medicationId)
            defer { heard.restore()
                cleanUp()
            }
            let repo = try repository(.failure(.server(status: 422, code: "medications.intake.refused", message: "no")))
            await #expect(throws: HLError.self) {
                try await repo.recordFromReminder(medicationId: medicationId, scheduledFor: slot, status: .taken)
            }
            #expect(heard.doses.isEmpty)
        }

        @Test("both Live Activity buttons write through the same call")
        func liveActivityButtons() async throws {
            let heard = Announcements(medicationId: medicationId)
            defer { heard.restore()
                cleanUp()
            }
            let keychain = InMemoryKeychain()
            try keychain.setString("test-bearer", forKey: KeychainKey.authToken)
            let api = OneAnswerAPI(.success(Self.bulkLanded))
            let outbox = try OutboxQueue(inMemory: true)
            let deps = IntentDependencies.Resolved(
                keychain: keychain,
                api: api,
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: api, outbox: outbox, ownDoseLedger: ResolvedDoseLedger(url: ledgerURL)),
                moodRepo: MoodRepository(api: api, outbox: outbox)
            )
            let outcome = await MarkDoseFromLiveActivityIntent.recordTake(medicationId: medicationId, scheduledFor: slot, deps: deps)
            #expect(outcome == .recorded)
            #expect(heard.doses == [OwnDoseWrite.Dose(medicationId: medicationId, slots: [slot], taken: true)])
        }
    }
#endif
