import Foundation
@testable import HealthLog
import SwiftData
import Testing
import WatchConnectivity

/// **#364, #366 — a tap on the wrist against the phone as it really
/// runs**: the store, its cache and its repository are the app's own, only the
/// server is played. Loading and tapping happen at once, answers come late,
/// and the day turns in between.
@MainActor
@Suite("Watch doses: tap, load and midnight at once (#364, #366)", .serialized)
struct WatchDoseInterplayTests {
    // MARK: - P1: later, then taken

    @Test("later and taken arriving together are both written, the take last", arguments: ["row", "placeholder"])
    func laterThenTaken(kind: String) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let slot = world.today(hour: 11)
        world.wire()
        world.server.today = [WatchWorld.row("r-11", at: slot)]
        await world.store.load(force: true)
        world.server.writeDelay = .milliseconds(120)
        let id = kind == "row" ? "r-11" : MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: slot)

        world.deliver(.markIntake(intakeId: id, status: .snoozed, at: .now))
        world.deliver(.markIntake(intakeId: id, status: .taken, at: .now))
        await world.until { world.server.writes.count == 2 && world.store.todayIntakes.first?.status == .taken }

        #expect(world.server.writes.map(\.status) == ["snoozed", "taken"])
        #expect(world.store.todayIntakes.first?.status == .taken)
    }

    @Test("a second write of the same dose is only 'saved' when the running one says the same and lands")
    func runningWriteDecides() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11))]
        await world.store.load(force: true)
        world.server.writeDelay = .milliseconds(120)
        world.server.refusesWrites = true

        async let phone = world.store.markIntakeQuick(intakeId: "r-11", status: .taken)
        await Task.yield()
        async let wrist = AppContainer.handleWatchMark(intakeId: "r-11", status: .taken, at: .now, in: world.store)
        let outcomes = await (phone, wrist)
        #expect(outcomes.0 != .success)
        #expect(outcomes.1 == .failed, "the running write was refused, so nothing is saved")
    }

    // MARK: - P2: a tap while the day's list is still on its way

    @Test("the morning's first tap during the load sends no day with a single dose")
    func tapDuringLoad() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let morning = world.today(hour: 11)
        world.server.today = [
            WatchWorld.row("r-11", at: morning), WatchWorld.row("r-13", at: world.today(hour: 13)), WatchWorld.row(
                "r-20",
                at: world.today(hour: 20)
            )
        ]
        try await world.seedMedications()
        world.server.todayDelay = .milliseconds(300)
        world.server.writeDelay = .milliseconds(30)
        world.wire()

        let load = Task { await world.store.load(force: true) }
        await world.until { world.store.hasLoadedMedications }
        world.deliver(.markIntake(
            intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: morning), status: .taken, at: .now
        ))
        await load.value
        await world.until { world.link.sent.last?.takenCount == 1 && world.link.sent.last?.doses.count == 3 }

        #expect(world.link.sent.allSatisfy { $0.doses.count == 3 }, "\(world.link.sent.map(\.doses.count))")
        #expect(world.link.sent.last?.takenCount == 1)
        #expect(world.server.writes.map(\.status) == ["taken"])
        #expect(world.server.writes.map(\.path) == ["/api/medications/intake"], "the tap marks the server's own row")
    }

    @Test("a list the phone's own tap outran is read once more")
    func droppedListIsReadAgain() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let morning = world.today(hour: 11)
        world.server.today = [WatchWorld.row("r-11", at: morning), WatchWorld.row("r-20", at: world.today(hour: 20))]
        world.server.todayDelay = .milliseconds(150)
        try await world.seedMedications()
        world.wire()

        let load = Task { await world.store.load(force: true) }
        await world.until { world.store.hasLoadedMedications }
        _ = await world.store.markIntakeQuick(
            intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: morning), status: .taken
        )
        await load.value

        #expect(world.store.todayIntakes.map(\.id) == ["r-11", "r-20"])
        #expect(world.link.sent.allSatisfy { $0.doses.count == 2 })
        #expect(world.link.sent.last?.takenCount == 1)
    }

    @Test("without today's list nothing goes out, whatever the store holds", arguments: [true, false])
    func noListNoSnapshot(tapped: Bool) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.isOffline = true
        try await world.seedMedications()
        world.wire()
        await world.store.load(force: true)
        if tapped {
            _ = await AppContainer.handleWatchMark(
                intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: world.today(hour: 11)),
                status: .taken, at: .now, in: world.store
            )
        }
        world.coordinator.pushCurrent()
        await world.settle()
        #expect(world.link.sent.isEmpty)
    }

    // MARK: - P3: taken on Saturday for Sunday

    @Test("a dose already taken for tomorrow is not named for tomorrow, on the watch and on the phone widget")
    func resolvedTomorrow() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11))]
        await world.store.load(force: true)
        world.store._testForceSet(medications: [WatchWorld.daily(hour: 11)])
        let tomorrow = world.today(hour: 11).addingTimeInterval(24 * 3600)
        #expect(world.snapshot().extras?.upcomingDoses?.map(\.scheduledAt) == [tomorrow])

        world.store.noteResolvedSlot(medicationId: "m1", slotAt: tomorrow)
        #expect(world.snapshot().extras?.upcomingDoses == [])
    }

    // MARK: - P5: more than six hours ahead

    @Test("a dose far ahead that only has a placeholder is not booked as an extra dose")
    func farAheadIsRefused() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11))]
        await world.store.load(force: true)
        let evening = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: world.today(hour: 20))
        let outcome = await AppContainer.handleWatchMark(intakeId: evening, status: .taken, at: .now, in: world.store)
        #expect(outcome == .failed)
        #expect(world.server.writes.isEmpty)
    }

    @Test("a dose far ahead with a row of its own is marked on that row, also when the list was not there yet")
    func farAheadWithRow() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-20", at: world.today(hour: 20))]
        let evening = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: world.today(hour: 20))
        let outcome = await AppContainer.handleWatchMark(intakeId: evening, status: .taken, at: .now, in: world.store)
        #expect(outcome == .saved)
        #expect(world.server.writes.map(\.path) == ["/api/medications/intake"])
    }

    // MARK: - P8: the same stamp after midnight

    @Test("the server naming yesterday's stamp does not make yesterday's list today's")
    func sameStampAfterMidnight() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11), status: .taken)]
        try await world.seedMedications()
        world.wire()
        await world.store.load(force: true)
        let stamp = MedicationFreshnessStamp(medicationsUpdatedAt: Date(timeIntervalSince1970: 1), intakesLive: 1)
        world.store.contract.loadedStamp = stamp
        await world.settle()
        let before = world.link.sent.count
        #expect(before > 0)

        world.crossMidnight()
        world.server.isOffline = true
        await world.store.reconcileFreshness(serverStamp: stamp)
        world.coordinator.pushCurrent()
        #expect(world.link.sent.count == before, "yesterday's list, empty for today, stays on the phone")

        // Online again the new day's list is read, though the stamp is the same.
        world.server.isOffline = false
        world.server.today = [WatchWorld.row("n-11", at: world.today(hour: 11))]
        await world.store.reconcileFreshness(serverStamp: stamp)
        await world.settle()
        #expect(world.link.sent.last?.doses.map(\.id) == ["n-11"])
    }

    // MARK: - P10: later before the phone has the row

    @Test("later on a dose sent ahead finds the row the server has by now")
    func laterFindsTheRow() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11))]
        let ahead = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: world.today(hour: 11))
        let outcome = await AppContainer.handleWatchMark(intakeId: ahead, status: .snoozed, at: .now, in: world.store)
        #expect(outcome == .saved)
        #expect(world.server.writes.map(\.status) == ["snoozed"])
    }
}

/// **#366 — around midnight, offline, and across a restart.**
@MainActor
@Suite("Watch doses: midnight, offline, restart (#366)", .serialized)
struct WatchDoseMidnightTests {
    /// 23:something, a dose from 22:30 still open.
    private func evening(taken: Bool = false) async throws -> (world: WatchWorld, late: Date) {
        let world = try await WatchWorld(hour: 23)
        let late = world.today(hour: 22).addingTimeInterval(1800)
        world.wire()
        world.server.today = [WatchWorld.row("late", at: late, status: taken ? .taken : .pending)]
        await world.store.load(force: true)
        return (world, late)
    }

    @Test("P4: an evening dose still open goes along after midnight, is not counted, and can be taken")
    func lateDose() async throws {
        let (world, late) = try await evening()
        defer { world.cleanUp() }
        // The evening went by since the list was read.
        world.store.doseConfirmation.asOf = Date.now.addingTimeInterval(-600)
        world.crossMidnight()
        let morning = world.today(hour: 8)
        world.server.today = [WatchWorld.row("n-8", at: morning)]
        await world.store.load(force: true)
        world.store._testForceSet(medications: [WatchWorld.daily(hour: 8)])

        let night = world.snapshot()
        #expect(night.doses.map(\.id) == ["late", "n-8"])
        #expect(night.doses.first?.isFromDayBefore == true)
        #expect(night.scheduledCount == 1)
        #expect(night.nextOpenDose()?.id == "late")

        world.deliver(WatchAction(
            kind: .markIntake(intakeId: "late", status: .taken, at: .now), dose: WatchDoseRef(medicationID: "m1", slot: late)
        ))
        await world.until { !world.server.writes.isEmpty }
        #expect(world.server.writes.map(\.path) == ["/api/medications/intake/bulk"], "booked by its slot")
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])
        // A fresh list about today does not bring it back.
        await world.store.load(force: true)
        await world.store.load(force: true)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])
    }

    @Test("P3: a late dose taken before midnight is not named after it, on the phone widget either")
    func lateDoseTaken() async throws {
        let (world, late) = try await evening(taken: true)
        defer { world.cleanUp() }
        world.crossMidnight()
        world.server.today = [WatchWorld.row("n-8", at: world.today(hour: 8))]
        await world.store.load(force: true)
        #expect(world.snapshot().doses.map(\.id) == ["n-8"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = world.store.profileTimeZone
        let medication = WatchWorld.daily(hour: 23, minute: 30)
        #expect(calendar.component(.hour, from: late) == 23, "the fixture's dose is on the plan")
        let widget = WidgetSnapshot.make(
            medications: [medication], derivedIntakes: world.store.derivedTodayIntakes,
            resolvedElsewhere: world.store.resolvedDosesOfOtherDays(), calendar: calendar
        )
        #expect(widget.nextDose == nil)
        #expect(widget.compliance.scheduled == 1, "other days are not counted")
    }

    @Test("P11: taken on the phone while it is offline in the morning, the watch hears of it")
    func offlineMorning() async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        let morning = world.today(hour: 11)
        let dose = WatchSnapshot.Dose(
            id: "ahead", medicationName: "Lisinopril", doseText: "", scheduledAt: morning, isTaken: false, isActionable: true,
            isInjection: false, medicationID: "m1"
        )
        let lastNight = Date.now.addingTimeInterval(-14 * 3600)
        world.link.before = WatchSnapshot(
            doses: [], scheduledCount: 0, takenCount: 0, recentMoodScore: nil, signedIn: true, generatedAt: lastNight,
            dosesAsOf: lastNight, ownerHash: WatchOwnerHash.of(userID: "account-a"), extras: WatchSnapshotExtras(upcomingDoses: [dose])
        )
        world.server.isOffline = true
        world.wire()
        let store = world.store
        world.coordinator.doseReload = { await store.load(force: true) }

        _ = await world.store.markIntakeQuick(
            intakeId: MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: morning), status: .taken
        )
        world.coordinator.doseWasRecorded()
        await world.until { !world.link.sent.isEmpty }
        let sent = try #require(world.link.sent.last)
        #expect(sent.extras?.upcomingDoses?.map(\.isTaken) == [true])
        #expect(sent.generatedAt == lastNight, "the rest is as old as it was")
        #expect(sent.doses.isEmpty)
    }

    @Test("a skip or a later tapped on an old picture never takes a take back", arguments: [IntakeStatus.skipped, .snoozed])
    func takeStands(status: IntakeStatus) async throws {
        let world = try await WatchWorld()
        defer { world.cleanUp() }
        world.server.today = [WatchWorld.row("r-11", at: world.today(hour: 11), status: .taken)]
        await world.store.load(force: true)
        let outcome = await AppContainer.handleWatchMark(intakeId: "r-11", status: status, at: .now, in: world.store)
        #expect(outcome == .failed)
        #expect(world.server.writes.isEmpty)
    }

    @Test("a dose action the process could not finish is handled by the next one, once")
    func unfinishedAction() async {
        let action = WatchAction.markIntake(intakeId: "r-1", status: .taken, at: .now)
        let inbox = WatchActionInbox.ofOneTest()
        let first = WatchSessionCoordinator(inbox: inbox)
        var began = false
        first.onMarkIntake = { _, _, _, _ in
            began = true
            return await withUnsafeContinuation { (_: UnsafeContinuation<WatchAckOutcome, Never>) in }
        }
        first.receive(action)
        #expect(await eventually { began })

        var handled = 0
        let second = WatchSessionCoordinator(inbox: inbox)
        second.onMarkIntake = { id, _, _, _ in
            if id == "r-1" { handled += 1 }
            return .saved
        }
        second.takeUpUnanswered()
        #expect(await eventually { handled == 1 })
        second.takeUpUnanswered()
        second.receive(action)
        #expect(await stays { handled == 1 }, "answered from memory")
    }
}

// MARK: - The world

@MainActor
struct WatchWorld {
    let server: PlayedServer
    let store: MedicationsStore
    let repo: MedicationsRepository
    let outbox: OutboxQueue
    let coordinator = WatchSessionCoordinator(inbox: .ofOneTest())
    let link: RecordingWatchLink
    private let moodStore: MoodStore
    private let measurementsStore: MeasurementsStore
    private let cache: SWRCache
    private let queue: Queue
    private let files: URL
    private let zone: Zone
    private let hour: Int

    /// The outbox on disk, and the key its rows are sealed with.
    private struct Queue {
        let rows: ModelContainer
        let keychain = InMemoryKeychain()
    }

    /// The account zone, chosen by the hour it is there now (noon, unless a
    /// test asks for the evening), so the tests hold at any time of day.
    private final class Zone: @unchecked Sendable {
        var current: TimeZone

        init(hour: Int) {
            var offset = hour - Int(Date.now.timeIntervalSince1970 / 3600) % 24
            if offset > 12 { offset -= 24 }
            current = TimeZone(secondsFromGMT: offset * 3600) ?? .gmt
        }
    }

    init(hour: Int = 12) async throws {
        let files = FileManager.default.temporaryDirectory
            .appendingPathComponent("watch-world-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try await self.init(
            hour: hour, zone: Zone(hour: hour), server: PlayedServer(), link: RecordingWatchLink(),
            cache: SWRCache(modelContainer: SWRCache.makeInMemory()), queue: Queue(rows: OutboxStore.makeInMemory()), files: files
        )
    }

    /// The next process: what was on disk is there, what was in memory is not.
    func restarted() async throws -> WatchWorld {
        try await WatchWorld(
            hour: hour,
            zone: zone,
            server: server,
            link: RecordingWatchLink(before: link.lastSent()),
            cache: cache,
            queue: queue,
            files: files
        )
    }

    private init(
        hour: Int, zone: Zone, server: PlayedServer, link: RecordingWatchLink, cache: SWRCache, queue: Queue, files: URL
    ) async throws {
        self.hour = hour
        self.zone = zone
        self.server = server
        self.link = link
        self.cache = cache
        self.queue = queue
        self.files = files
        let ledger = ResolvedDoseLedger(url: files.appendingPathComponent("ledger.json"))
        outbox = OutboxQueue(
            testContainer: queue.rows, currentOwnerProvider: { "account-a" }, currentAuthTokenProvider: { "token" }
        )
        await outbox.useCipher(OutboxPayloadCipher(keychain: queue.keychain))
        repo = MedicationsRepository(api: server, outbox: outbox, ownDoseLedger: ledger)
        store = MedicationsStore(repo: repo, swr: SWRCoordinator(cache: cache, reachability: Online()))
        store.resolvedDoseLedger = ledger
        store.externalTakeLog = ExternalTakeLog(url: nil)
        store.derivedIntakeSynthesisEnabledProvider = { false }
        store.contract.doseDays = UserDefaults(suiteName: files.lastPathComponent).map { DoseDayLedger(defaults: $0) }
        store.profileTimeZoneProvider = { zone.current }
        coordinator.link = link
        moodStore = try MoodStore(repo: MoodRepository(api: server, outbox: OutboxQueue(inMemory: true)))
        measurementsStore = try MeasurementsStore(repo: MeasurementsRepository(api: server, outbox: OutboxQueue(inMemory: true)))
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: files)
        UserDefaults.standard.removePersistentDomain(forName: files.lastPathComponent)
    }

    var calendar: Calendar {
        WatchSnapshot.dayCalendar(accountTimeZone: zone.current)
    }

    func glance() -> WatchSnapshot.DoseGlance {
        snapshot().doseGlance(calendar: calendar)
    }

    /// What the phone widget would name now.
    func widget() -> WidgetSnapshot {
        WidgetSnapshot.make(
            medications: store.medications, derivedIntakes: store.derivedTodayIntakes,
            resolvedElsewhere: store.resolvedDosesOfOtherDays(), calendar: calendar
        )
    }

    /// The app's own wiring: gate, pushes and actions.
    func wire() {
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        try? keychain.setString("account-a", forKey: KeychainKey.userID)
        AppContainer.wireWatchCompanion(
            coordinator: coordinator, medicationsStore: store, moodStore: moodStore,
            measurementsStore: measurementsStore, keychain: keychain
        )
        let previous = store.onIntakesDidChange
        store.onIntakesDidChange = { [weak store] in
            previous?()
            store?.keepDoseDays()
        }
    }

    /// The server says it answers `alreadyTaken` itself (1.49.0), as the
    /// phone learns it from the feature list.
    func openCapabilities(_ more: Set<MedicationCapability> = []) async {
        let suite = files.lastPathComponent
        MedicationCapabilities.record(more.union([.bulkAlreadyTaken, .undoPrecondition]), defaults: UserDefaults(suiteName: suite))
        store.contract.capabilityDefaults = UserDefaults(suiteName: suite)
        await repo.useCapabilitySuite(suite)
    }

    /// The outbox sends what waits, with the app's own replay.
    func replay() async {
        await OutboxReplayService(
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: server, outbox: outbox),
            moodRepo: MoodRepository(api: server, outbox: outbox),
            medicationsRepo: repo,
            currentUserProvider: { "account-a" },
            attemptBackoff: 0
        ).runOnce()
    }

    func deliver(_ action: WatchAction) {
        coordinator.session(.default, didReceiveUserInfo: WatchTransport.encode(action: action))
    }

    func snapshot() -> WatchSnapshot {
        AppContainer.watchSnapshot(medicationsStore: store, moodStore: nil, coordinator: coordinator, signedIn: true)
    }

    /// A medication list on disk, so the medications are there before today's
    /// doses are.
    func seedMedications(_ medication: Medication = WatchWorld.daily(hour: 11)) async throws {
        try await seedMedications([medication])
    }

    func seedMedications(_ medications: [Medication]) async throws {
        try await cache.write(.medicationsList, payload: JSONEncoder.hlDefault.encode(medications), at: .now)
    }

    /// The account's day turns.
    func crossMidnight() {
        if hour == 23 {
            zone.current = TimeZone(secondsFromGMT: zone.current.secondsFromGMT() + 3600) ?? .gmt
            return
        }
        zone.current = TimeZone(secondsFromGMT: zone.current.secondsFromGMT() + 12 * 3600)
            ?? TimeZone(secondsFromGMT: zone.current.secondsFromGMT() - 13 * 3600) ?? .gmt
    }

    func today(hour: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone.current
        return calendar.startOfDay(for: .now).addingTimeInterval(Double(hour) * 3600)
    }

    func until(_ condition: () -> Bool) async {
        for _ in 0 ..< 300 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await settle()
    }

    func settle() async {
        try? await Task.sleep(for: .milliseconds(60))
    }

    nonisolated static func row(_ id: String, at slot: Date, status: IntakeStatus = .pending, via: String? = nil) -> MedicationIntake {
        MedicationIntake(
            id: id, medicationId: "m1", scheduledAt: slot, takenAt: status == .taken ? slot : nil, status: status, takenVia: via,
            doseState: ServerDoseState(state: status == .taken ? "taken" : "upcoming", dueAt: slot, slotInstant: slot)
        )
    }

    static func daily(hour: Int, minute: Int = 0) -> Medication {
        daily(hours: [hour], minute: minute)
    }

    static func daily(hours: [Int], minute: Int = 0) -> Medication {
        Medication(
            id: "m1", name: "Lisinopril", dose: "5 mg",
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .daily, timesOfDay: hours.map { TimeOfDay(hour: $0, minute: minute) },
                reminderGraceMinutes: 180, windowStart: TimeOfDay(hour: hours[0], minute: minute)
            )]),
            notificationsEnabled: true, active: true
        )
    }

    private final class Online: ReachabilityProviding, @unchecked Sendable {
        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { continuation in
                continuation.yield(true)
                continuation.finish()
            } }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }
}
