import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

private typealias Measurement = HealthLog.Measurement

/// **#366 — the watch keeps what the phone has not loaded, and hears of
/// every intake once.**
@MainActor
@Suite("Watch data from the phone (#366)")
struct WatchKnownDataTests {
    private static let noon = Date(timeIntervalSince1970: 1_798_027_200)
    private static let owner = "owner-a"
    private static let gmt: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static func reading(_ kind: MetricKind, _ value: String, minutesAgo: Double) -> WatchSnapshot.LatestMeasurement {
        .init(
            kindRaw: kind.rawValue, title: kind.rawValue, formattedValue: value, unit: "u", symbol: "heart",
            recordedAt: noon.addingTimeInterval(-minutesAgo * 60)
        )
    }

    private static func dose(_ id: String = "d8", taken: Bool = false) -> WatchSnapshot.Dose {
        .init(
            id: id, medicationName: "Lisinopril", doseText: "5 mg", scheduledAt: noon, isTaken: taken,
            isActionable: !taken, isInjection: false, medicationID: "m1"
        )
    }

    private static func snapshot(
        doses: [WatchSnapshot.Dose] = [],
        mood: Int? = nil,
        moods: Int = 0,
        score: WatchSnapshot.HealthScoreGlance? = nil,
        latest: WatchSnapshot.LatestMeasurement? = nil,
        owner: String? = owner,
        signedIn: Bool = true,
        extras: WatchSnapshotExtras? = nil,
        at generatedAt: Date = noon
    ) -> WatchSnapshot {
        WatchSnapshot(
            doses: doses, scheduledCount: doses.count, takenCount: doses.count(where: \.isTaken), recentMoodScore: mood,
            moodCountToday: moods, signedIn: signedIn, healthScore: score, latestMeasurement: latest,
            generatedAt: generatedAt, ownerHash: owner, extras: extras
        )
    }

    private static let full = snapshot(
        mood: 4, moods: 2, score: .init(score: 82, band: "green", asOf: noon), latest: reading(.weight, "72.4", minutesAgo: 60),
        extras: WatchSnapshotExtras(rings: [WatchRing(
            id: "SLEEP_SCORE", name: "Sleep score", shortName: "Sleep", valueText: "82", fraction: 0.82,
            band: "green", day: "2026-12-23", isStale: false
        )]),
        at: noon.addingTimeInterval(-3600)
    )
    private static let nothing = WatchLoadedParts(score: false, readings: false, mood: false, rings: false)

    // MARK: - F6: not loaded is not empty

    @Test("a process that loaded only the medications empties nothing")
    func freshProcessKeepsEverything() {
        let kept = Self.snapshot(doses: [Self.dose()]).keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt)
        #expect(kept.healthScore == Self.full.healthScore)
        #expect(kept.latestMeasurement == Self.full.latestMeasurement)
        #expect(kept.recentMoodScore == 4)
        #expect(kept.moodCountToday == 2)
        #expect(kept.extras?.rings == Self.full.extras?.rings)
        #expect(kept.doses.count == 1, "the doses are this process's own")
    }

    @Test("what a store has loaded stands, also when it is empty")
    func loadedEmptyIsTheTruth() {
        #expect(Self.snapshot().keepingKnown(from: Self.full, loaded: .all, calendar: Self.gmt) == Self.snapshot())
    }

    @Test("a reading or a mood logged on the wrist comes on top of what was known")
    func wristEntriesComeOnTop() {
        let newer = Self.snapshot(mood: 2, moods: 1, latest: Self.reading(.pulse, "61", minutesAgo: 1))
            .keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt)
        #expect(newer.latestMeasurement?.formattedValue == "61")
        #expect(newer.recentMoodScore == 2)
        #expect(newer.moodCountToday == 3)

        let backdated = Self.snapshot(latest: Self.reading(.pulse, "61", minutesAgo: 600))
            .keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt)
        #expect(backdated.latestMeasurement?.formattedValue == "72.4")
    }

    @Test("another account, a sign-out and yesterday's mood are not carried over")
    func keepsOnlyWhatBelongs() {
        let other = Self.snapshot(owner: "owner-b")
        #expect(other.keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt) == other)
        let out = Self.snapshot(owner: nil, signedIn: false)
        #expect(out.keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt) == out)
        let tomorrow = Self.snapshot(at: Self.noon.addingTimeInterval(86400))
            .keepingKnown(from: Self.full, loaded: Self.nothing, calendar: Self.gmt)
        #expect(tomorrow.moodCountToday == 0)
        #expect(tomorrow.recentMoodScore == nil)
        #expect(tomorrow.healthScore?.score == 82, "the score stays, with the day it is from")
    }

    @Test("hiding the medication name takes the fast lane to the face")
    func hiddenNameReachesTheFace() {
        let named = Self.snapshot(doses: [Self.dose()])
        let hidden = Self.snapshot(doses: [Self.dose()], extras: WatchSnapshotExtras(hidesMedicationNames: true))
        let link = RecordingWatchLink(before: named)
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.push(named)
        #expect(link.faceUpdates.isEmpty)
        coordinator.push(hidden)
        #expect(link.faceUpdates.map(\.hidesMedicationNames) == [true])
        #expect(!hidden.saysTheSame(as: named))
    }

    @Test("a coordinator in a fresh process sends the known score, not an empty one")
    func coordinatorKeepsKnown() throws {
        let link = RecordingWatchLink(before: Self.full)
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.ownerHashProvider = { Self.owner }
        coordinator.loadedPartsProvider = { Self.nothing }
        coordinator.readingsProvider = { $0 }
        let store = try Self.medicationsStore()
        coordinator.snapshotProvider = { [weak coordinator] in
            AppContainer.watchSnapshot(medicationsStore: store, moodStore: nil, coordinator: coordinator, signedIn: true, now: Self.noon)
        }
        coordinator.pushCurrent()
        #expect(link.sent.last?.healthScore?.score == 82)
        #expect(link.sent.last?.latestMeasurement?.formattedValue == "72.4")

        // After a sign-out nothing of it comes back.
        coordinator.pushLogoutReset()
        #expect(link.sent.last?.isCleared == true)
        #expect(link.withdrawals == 1, "an undelivered fast lane snapshot must not arrive after the wipe")
        coordinator.pushCurrent()
        #expect(link.sent.last?.healthScore == nil)
    }

    // MARK: - F7: one push per intake

    @Test("a dose recorded outside the store is taken on the watch, with exactly one push")
    func widgetTakeReachesTheWatchOnce() async throws {
        let ledgerURL = FileManager.default.temporaryDirectory.appendingPathComponent("watch-ledger-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: ledgerURL)
            try? FileManager.default.removeItem(atPath: ledgerURL.path + ".lock")
        }
        let slot = Calendar.current.startOfDay(for: .now).addingTimeInterval(8 * 3600)
        let store = try Self.medicationsStore()
        store.resolvedDoseLedger = ResolvedDoseLedger(url: ledgerURL)
        store._testForceSet(medications: [Self.medication()])
        store._testForceSet(todayIntakes: [MedicationIntake(id: "i1", medicationId: "m1", scheduledAt: slot, status: .pending)])
        store.doseConfirmation.asOf = Date().addingTimeInterval(-600)

        let link = RecordingWatchLink()
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.ownerHashProvider = { Self.owner }
        coordinator.snapshotProvider = { [weak coordinator] in
            AppContainer.watchSnapshot(medicationsStore: store, moodStore: nil, coordinator: coordinator, signedIn: true)
        }
        coordinator.pushCurrent()
        #expect(link.sent.last?.doses.first?.isTaken == false)

        ResolvedDoseLedger(url: ledgerURL).record(ResolvedDose(
            medicationId: "m1", slotAt: slot, takenAt: .now, outcome: .taken, origin: ResolvedDose.ownWriteOrigin
        ))
        coordinator.doseWasRecorded()
        await Self.settle()
        #expect(link.sent.count == 2)
        #expect(link.sent.last?.doses.first?.isTaken == true)
        #expect(link.faceUpdates.count == 1, "a changed dose takes the fast lane to the face")

        // The store's own hooks fire for the same intake: nothing new to say.
        coordinator.pushCurrentCoalesced()
        await Self.settle()
        coordinator.doseWasRecorded()
        await Self.settle()
        #expect(link.sent.count == 2)
    }

    @Test("a dose recorded before the store has loaded reads today's doses")
    func coldProcessLoads() async {
        let coordinator = WatchSessionCoordinator()
        coordinator.link = RecordingWatchLink()
        coordinator.snapshotProvider = { nil }
        var reloads = 0
        coordinator.doseReload = { reloads += 1 }
        coordinator.doseWasRecorded()
        await Self.settle()
        #expect(reloads == 1)
    }

    @Test("a score change goes out as the context only")
    func scoreSparesTheFastLane() {
        let link = RecordingWatchLink()
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.push(Self.snapshot(doses: [Self.dose()]))
        coordinator.push(Self.snapshot(doses: [Self.dose()], score: .init(score: 70, band: nil)))
        #expect(link.sent.count == 2)
        #expect(link.faceUpdates.isEmpty)
        coordinator.push(Self.snapshot(doses: [Self.dose(taken: true)]))
        #expect(link.faceUpdates.count == 1)
    }

    // MARK: - The watch app asks

    @Test("the request loads once however often it comes, then pushes")
    func refreshLoadsAndPushes() async {
        let link = RecordingWatchLink()
        let coordinator = WatchSessionCoordinator()
        coordinator.link = link
        coordinator.snapshotProvider = { Self.snapshot(doses: [Self.dose()]) }
        var loads = 0
        coordinator.dataRefresh = {
            loads += 1
            await Self.settle()
        }
        async let first: Void = coordinator.refreshForWatch()
        async let second: Void = coordinator.refreshForWatch()
        _ = await (first, second)
        #expect(loads == 1)
        #expect(!link.sent.isEmpty)
        let before = link.sent.count
        await coordinator.refreshForWatch()
        #expect(loads == 1, "just loaded")
        #expect(link.sent.count == before + 1, "but the watch gets an answer")
    }

    @Test("the request is no action, and an older phone reads past it")
    func requestIsNoAction() {
        let request = WatchTransport.refreshRequest()
        #expect(WatchTransport.isRefreshRequest(request))
        #expect(WatchTransport.decodeAction(request) == nil)
        #expect(!WatchTransport.isRefreshRequest(WatchTransport.encode(action: .logMood(score: 3, at: .now))))
    }

    // MARK: - Readings

    private static func row(_ kind: MetricKind, _ value: Double, daysAgo: Double) -> Measurement {
        Measurement(
            id: "\(kind.rawValue)-\(daysAgo)", kind: kind, recordedAt: noon.addingTimeInterval(-daysAgo * 86400),
            value: kind == .bloodPressure ? .bloodPressure(systolic: value, diastolic: 80) : .scalar(value)
        )
    }

    @Test("readings travel with their trend, the four usual ones first")
    func readingsAreOrdered() throws {
        let page = [
            Self.row(.bodyFat, 20, daysAgo: 0), Self.row(.weight, 72, daysAgo: 1), Self.row(.weight, 73, daysAgo: 2),
            Self.row(.bloodPressure, 128, daysAgo: 3), Self.row(.steps, 40, daysAgo: 0)
        ]
        let readings = WatchReading.current(page: page, known: [], pageIsComplete: true, deletedKinds: [], units: .standard)
        #expect(readings.map(\.id) == ["bloodPressure", "weight", "bodyFat"])
        let weight = try #require(readings.first { $0.id == "weight" })
        #expect(weight.trend.map(\.value) == [73.0, 72.0])
    }

    @Test("a page that may be cut off keeps a rarer reading, a complete one or a delete drops it")
    func partialPageKeepsReadings() {
        let known = WatchReading.current(
            page: [Self.row(.weight, 72, daysAgo: 9)], known: [], pageIsComplete: true, deletedKinds: [], units: .standard
        )
        func ids(_ page: [Measurement], complete: Bool, deleted: Set<String> = []) -> [String] {
            WatchReading.current(page: page, known: known, pageIsComplete: complete, deletedKinds: deleted, units: .standard).map(\.id)
        }
        let pulse = [Self.row(.pulse, 60, daysAgo: 0)]
        #expect(ids(pulse, complete: false) == ["weight", "pulse"])
        #expect(ids(pulse, complete: true) == ["pulse"])
        #expect(ids(pulse, complete: false, deleted: ["weight"]) == ["pulse"])
        #expect(ids([], complete: false) == ["weight"], "nothing loaded yet")
    }

    // MARK: - An empty day

    @Test("the phone sends an empty day again once it has read it, and not each time it is read again")
    func emptyDayIsSentOnce() {
        func empty(asOf: Date?, at now: Date) -> WatchSnapshot {
            WatchSnapshot.make(medications: [], derivedIntakes: [], recentMoods: [], signedIn: true, dosesAsOf: asOf, now: now)
        }
        let unread = empty(asOf: nil, at: Self.noon)
        let read = empty(asOf: Self.noon, at: Self.noon)
        #expect(!read.saysTheSame(as: unread))
        #expect(read.saysTheSame(as: empty(asOf: Self.noon.addingTimeInterval(600), at: Self.noon.addingTimeInterval(600))))
    }

    // MARK: - Tomorrow's doses

    private static func medication(reminders: Bool = true, dose: String = "5 mg") -> Medication {
        Medication(
            id: "m1", name: "Lisinopril", dose: dose,
            schedule: MedicationSchedule(entries: [ScheduleEntry(
                cadence: .daily,
                timesOfDay: [TimeOfDay(hour: 8, minute: 0), TimeOfDay(hour: 20, minute: 0)],
                reminderGraceMinutes: 90,
                windowStart: TimeOfDay(hour: 8, minute: 0)
            )]),
            notificationsEnabled: reminders, active: true
        )
    }

    @Test("the evening snapshot carries the next day's doses under ids a tap can book")
    func upcomingDoses() throws {
        let evening = Self.noon.addingTimeInterval(9 * 3600)
        let doses = WatchSnapshot.upcomingDoses(
            medications: [Self.medication(reminders: false)], intakes: [], now: evening, calendar: Self.gmt
        )
        let morning = Self.gmt.startOfDay(for: Self.noon).addingTimeInterval(32 * 3600)
        #expect(doses.map(\.scheduledAt) == [morning, morning.addingTimeInterval(12 * 3600)])
        let first = try #require(doses.first)
        #expect(first.openUntil == morning.addingTimeInterval(90 * 60))
        #expect(first.isReminded == false, "named all the same")
        // Worded as today's doses are, not as it is stored.
        let tablets = Self.medication(dose: "2 tablets")
        let worded = WatchSnapshot.upcomingDoses(medications: [tablets], intakes: [], now: evening, calendar: Self.gmt)
        #expect(tablets.shownDose != tablets.dose)
        #expect(worded.first?.doseText == tablets.shownDose)
        let slot = try #require(MedicationsStore.parseSynthesizedPlaceholderID(first.id))
        #expect(slot.medicationId == "m1")
        #expect(slot.scheduledAt == morning)
    }

    @Test("a tap under the placeholder id marks the server's row of that slot once there is one")
    func placeholderFindsTheRow() async throws {
        let store = try Self.medicationsStore()
        let id = MedicationIntake.synthesizedPlaceholderID(medicationId: "m1", scheduledAt: Self.noon)
        func row(_ id: String) async -> String? {
            guard case let .row(row) = await AppContainer.watchTarget(for: id, dose: nil, in: store) else { return nil }
            return row.id
        }
        #expect(await row(id) == nil)
        store._testForceSet(todayIntakes: [
            MedicationIntake(id: "other", medicationId: "m2", scheduledAt: Self.noon, status: .pending),
            MedicationIntake(id: "row", medicationId: "m1", scheduledAt: Self.noon, status: .pending)
        ])
        #expect(await row(id) == "row")
        #expect(await row("row") == "row")
    }

    // MARK: - Size

    @Test("a full account stays under the size cap, today's doses untouched")
    func sizeCap() {
        let long = String(repeating: "Levothyroxin-Natrium ", count: 4)
        let doses = (0 ..< 24).map { index in
            WatchSnapshot.Dose(
                id: "synth:cmabcdefghijklmnopqrstuv\(index)|2026-12-24T08:00:00Z", medicationName: long, doseText: "100 Mikrogramm",
                scheduledAt: Self.noon, isTaken: false, isActionable: true, isInjection: false, openUntil: Self.noon,
                phase: "upcoming", isReminded: true, medicationID: "cmabcdefghijklmnopqrstuv\(index)"
            )
        }
        let readings = (0 ..< 12).map { index in
            WatchReading(
                latest: .init(
                    kindRaw: "kind\(index)", title: long, formattedValue: "17,1/10,9", unit: "kPa", symbol: "waveform.path.ecg",
                    recordedAt: Self.noon
                ),
                trend: (0 ..< 10).map { WatchReading.Point(at: Self.noon.addingTimeInterval(Double($0)), value: 128.123456789) }
            )
        }
        let big = Self.snapshot(doses: doses, extras: WatchSnapshotExtras(
            upcomingDoses: doses, readings: readings, rings: Self.full.extras?.rings,
            medications: (0 ..< 40).map { WatchMedicationName(id: "cmabcdefghijklmnopqrstuv\($0)", name: long) }
        ))
        #expect(big.wireBytes > WatchSnapshot.maxWireBytes)
        let fitted = big.fitted()
        #expect(fitted.wireBytes <= WatchSnapshot.maxWireBytes)
        #expect(fitted.doses == big.doses)
        #expect(fitted.extras?.upcomingDoses?.isEmpty == false, "the morning goes last")

        let small = Self.snapshot(doses: [Self.dose()], extras: Self.full.extras)
        #expect(small.fitted() == small)
    }

    // MARK: - Helpers

    private static func settle() async {
        for _ in 0 ..< 20 {
            await Task.yield()
        }
    }

    private static func medicationsStore() throws -> MedicationsStore {
        try MedicationsStore(repo: MedicationsRepository(api: OfflineAPI(), outbox: OutboxQueue(inMemory: true)))
    }

    private final class OfflineAPI: APIClientProtocol, @unchecked Sendable {
        func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
            throw HLError.offline
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.offline
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.offline
        }
    }
}

/// **#366 — the Home rings as the wrist gets them.**
@MainActor
@Suite("Watch rings (#366)")
struct WatchRingTests {
    @Test("in the order of Home, the server's band and day; the rest follows, the cycle only when chosen")
    func ringsFollowHome() throws {
        let morning = try HomeDFixtures.morning(HeroRingsTests.morningJSON)
        let rings = WatchRing.current(
            digest: nil, morning: morning, day: "2026-11-27", shortLabels: true, heroRings: true, isModuleEnabled: { _ in true }
        )
        #expect(rings.map(\.id) == ["CYCLE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE", "SLEEP_SCORE"])
        let doses = try #require(rings.first { $0.id == "MED_COMPLIANCE" })
        #expect(doses.valueText == "2/3")
        #expect(doses.band == "yellow")
        #expect(doses.day == "2026-11-27")
        #expect(rings.first { $0.id == "RECOVERY_SCORE" }?.band == nil)
        // #370: what Home shows is told apart from what a widget may add.
        #expect(rings.filter { $0.isOnHome == true }.map(\.id) == ["CYCLE", "MED_COMPLIANCE", "READINESS", "RECOVERY_SCORE"])
        #expect(rings.allSatisfy { $0.readDay == "2026-11-27" && $0.isOnHome != nil })

        let withoutCycle = try HomeDFixtures.morning(HeroRingsTests.morningJSON.replacingOccurrences(
            of: #""shown": ["CYCLE", "#, with: #""shown": ["#
        ))
        let quiet = WatchRing.current(
            digest: nil, morning: withoutCycle, day: nil, shortLabels: true, heroRings: true, isModuleEnabled: { _ in true }
        )
        #expect(!quiet.contains { $0.id == "CYCLE" })
    }

    @Test("an older server keeps the row it had, without a ring whose module is off")
    func olderServer() throws {
        let morning = try HomeDFixtures.morning(HeroRingsTests.morningJSON)
        let rings = WatchRing.current(
            digest: nil, morning: morning, day: nil, shortLabels: false, heroRings: false, isModuleEnabled: { $0 != .sleep }
        )
        #expect(rings.map(\.id) == ["READINESS"])
    }
}

// swiftlint:enable force_unwrapping
