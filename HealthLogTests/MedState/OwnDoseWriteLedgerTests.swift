import Foundation
@testable import HealthLog
import Testing

// 1.7 (F2) — a dose this device recorded itself is resolved in the shared
// App Group ledger: the widget, a reload and the next launch see it, a write
// the outbox gave up opens it again, and a state the server has not confirmed
// never reads as overdue.

@MainActor
@Suite("1.7 F2 — own takes in the shared dose ledger", .serialized)
struct OwnDoseWriteLedgerTests {
    // MARK: - World

    /// Today's intakes answer `intakes`; a write answers `saved` when
    /// `online`, else fails like a dropped connection.
    private final class ServerStub: APIClientProtocol, @unchecked Sendable {
        var intakes: [MedicationIntake]
        var online: Bool
        var todayFails = false

        init(intakes: [MedicationIntake], online: Bool) {
            self.intakes = intakes
            self.online = online
        }

        func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
            if T.self == [MedicationIntake].self {
                if todayFails { throw HLError.offline }
                if let value = intakes as? T { return value }
            }
            if T.self == MedicationIntakeWireDTO.self {
                guard online else { throw HLError.offline }
                let slot = intakes.first?.scheduledAt ?? .now
                let row = MedicationIntakeWireDTO(
                    id: "intake-1", medicationId: "med-1", scheduledFor: slot, takenAt: slot, takenVia: "IOS"
                )
                if let value = row as? T { return value }
            }
            if let empty = [ComplianceDay]() as? T { return empty }
            if let empty = [MedicationWireDTO]() as? T { return empty }
            throw HLError.offline
        }

        func sendVoid(_: APIRequest<EmptyPayload>) async throws {
            throw HLError.offline
        }

        func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
            throw HLError.offline
        }
    }

    private final class Reach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        init(online: Bool) {
            self.online = online
        }

        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { continuation in
                continuation.yield(online)
                continuation.finish()
            } }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    private struct World {
        let api: ServerStub
        let outbox: OutboxQueue
        let repo: MedicationsRepository
        let ledger: ResolvedDoseLedger
        let ledgerURL: URL
        let cache: SWRCache

        /// A store as a fresh process would build it, on the same outbox,
        /// cache and ledger file.
        @MainActor
        func makeStore(reachable: Bool = true) -> MedicationsStore {
            let swr = SWRCoordinator(cache: cache, reachability: Reach(online: reachable))
            let store = MedicationsStore(repo: repo, swr: swr)
            store.externalTakeLog = ExternalTakeLog(url: nil)
            store.derivedIntakeSynthesisEnabledProvider = { false }
            store.resolvedDoseLedger = ledger
            return store
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: ledgerURL)
            try? FileManager.default.removeItem(atPath: ledgerURL.path + ".lock")
        }
    }

    private func makeWorld(online: Bool, slot: Date) throws -> World {
        let api = ServerStub(intakes: [Self.pending(at: slot)], online: online)
        let outbox = try OutboxQueue(inMemory: true)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("own-dose-\(UUID().uuidString).json")
        let ledger = ResolvedDoseLedger(url: url)
        let repo = MedicationsRepository(api: api, outbox: outbox, ownDoseLedger: ledger)
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        return World(api: api, outbox: outbox, repo: repo, ledger: ledger, ledgerURL: url, cache: cache)
    }

    private static func slot(now: Date = .now) -> Date {
        // Never before today began: the store counts today in its profile zone.
        max(now.addingTimeInterval(-30 * 60), Calendar.current.startOfDay(for: now))
    }

    private static func pending(at slot: Date) -> MedicationIntake {
        MedicationIntake(
            id: "intake-1", medicationId: "med-1", scheduledAt: slot, status: .pending,
            doseState: ServerDoseState(state: "due", dueAt: slot, slotInstant: slot)
        )
    }

    private func makeReplay(_ world: World) -> OutboxReplayService {
        OutboxReplayService(
            outbox: world.outbox,
            measurementsRepo: MeasurementsRepository(api: world.api, outbox: world.outbox),
            moodRepo: MoodRepository(api: world.api, outbox: world.outbox),
            medicationsRepo: world.repo,
            currentUserProvider: { "account-f2" }
        )
    }

    // MARK: - Own write reaches the ledger

    @Test("the app's own take that landed stands in the ledger as an own write, bound to its key")
    func ownTakeLandsInLedger() async throws {
        let slot = Self.slot()
        let world = try makeWorld(online: true, slot: slot)
        defer { world.cleanUp() }
        let store = world.makeStore()
        await store.load()

        let outcome = await store.markIntakeQuick(intakeId: "intake-1", status: .taken)

        #expect(outcome == .success)
        let entry = try #require(world.ledger.read().first)
        #expect(entry.medicationId == "med-1")
        #expect(abs(entry.slotAt.timeIntervalSince(slot)) < 1)
        #expect(entry.origin == ResolvedDose.ownWriteOrigin)
        #expect(entry.writeKey?.isEmpty == false)
        #expect(!entry.isAwaitingUpload, "a landed write is superseded by the next server answer like a push entry")
        #expect(world.ledger.contains(medicationId: "med-1", slotAt: slot), "the widget reads the dose as resolved")
    }

    @Test("a notification, widget or Siri take that only reached the outbox is in the ledger, waiting for upload")
    func queuedReminderTakeIsInLedger() async throws {
        let slot = Self.slot()
        let world = try makeWorld(online: false, slot: slot)
        defer { world.cleanUp() }
        let key = IdempotencyKey()

        await #expect(throws: HLError.self) {
            _ = try await world.repo.recordFromReminderReturningReceipt(
                medicationId: "med-1", scheduledFor: slot, status: .taken, idempotencyKey: key
            )
        }

        let entry = try #require(world.ledger.read().first)
        #expect(entry.writeKey == key.raw)
        #expect(entry.isAwaitingUpload)
        #expect(entry.outcome == .taken)
        // Even a snapshot newer than the entry does not speak for the server.
        #expect(world.ledger.contains(medicationId: "med-1", slotAt: slot, recordedAfter: .now.addingTimeInterval(60)))
    }

    // MARK: - Reload, relaunch, dead letter

    @Test("a take in the outbox survives a reload and a relaunch; given up by the outbox, the dose is open again")
    func queuedTakeSurvivesReloadAndRelaunch() async throws {
        let slot = Self.slot()
        let world = try makeWorld(online: false, slot: slot)
        defer { world.cleanUp() }
        let store = world.makeStore()
        await store.load()
        #expect(store.todayIntakes.first?.status == .pending)

        let outcome = await store.markIntakeQuick(intakeId: "intake-1", status: .taken)
        #expect(outcome == .queued)

        // Reload: the server still answers "open", because it never saw the take.
        await store.load(force: true)
        #expect(store.todayIntakes.first?.status == .taken, "the queued take must not come back as open")

        // Relaunch: a new store in a new process, nothing in memory.
        let relaunched = world.makeStore()
        await relaunched.load()
        #expect(relaunched.todayIntakes.first?.status == .taken, "the queued take must survive a relaunch")
        // A fresh answer prunes what it supersedes, never the waiting entry.
        #expect(world.ledger.read().count == 1)

        // The server refuses the queued write for good: discarded or dead-lettered.
        let op = try #require(await world.outbox.snapshot.first)
        let replay = makeReplay(world)
        _ = await replay.onNonRetriable(op, error: HLError.server(status: 422, code: nil, message: "refused"), now: .now)
        #expect(world.ledger.read().isEmpty, "a dose that was never saved must not stay resolved")

        let afterDiscard = world.makeStore()
        await afterDiscard.load()
        #expect(afterDiscard.todayIntakes.first?.status == .pending, "open again")
    }

    @Test("a queued take the outbox delivered stops waiting, and the next server answer supersedes it")
    func deliveredTakeIsSuperseded() async throws {
        let slot = Self.slot()
        let world = try makeWorld(online: false, slot: slot)
        defer { world.cleanUp() }
        let store = world.makeStore()
        await store.load()
        _ = await store.markIntakeQuick(intakeId: "intake-1", status: .taken)
        let op = try #require(await world.outbox.snapshot.first)

        await makeReplay(world).completeDelivery(op)

        let entry = try #require(world.ledger.read().first)
        #expect(!entry.isAwaitingUpload)
        #expect(world.ledger.prune(recordedBefore: .now.addingTimeInterval(60)) == 1)
    }

    // MARK: - Ledger format

    @Test("the ledger file build 319 wrote still reads, and an entry of this build reads in build 319")
    func legacyLedgerFileIsReadable() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("own-dose-legacy-\(UUID().uuidString).json")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(atPath: url.path + ".lock")
        }
        // Byte for byte what the 319 encoder produced: no origin, no key.
        let recordedAt = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-600))
        let legacy = """
        [{"medicationId":"med-1","slotAt":"2026-11-22T07:00:00Z","takenAt":"2026-11-22T07:05:00Z",\
        "source":"WEB","recordedAt":"\(recordedAt)","intakeId":"intake-9","outcome":"taken"}]
        """
        try Data(legacy.utf8).write(to: url)
        let ledger = ResolvedDoseLedger(url: url)

        let old = try #require(ledger.read().first)
        #expect(old.medicationId == "med-1")
        #expect(old.origin == nil, "an entry without origin is a confirmation push")
        #expect(!old.isAwaitingUpload)
        #expect(old.wasTaken)

        ledger.record(ResolvedDose(
            medicationId: "med-2", slotAt: .now, outcome: .taken,
            origin: ResolvedDose.ownWriteOrigin, writeKey: "key-1", awaitsUpload: true
        ))
        #expect(ledger.read().count == 2, "the old entry stays next to the new one")

        // Build 319's reader: the same fields without the three new ones.
        struct Entry319: Decodable {
            let medicationId: String
            let slotAt: Date
            let recordedAt: Date
            let outcome: MedicationIntakeOutcome?
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let downgraded = try decoder.decode([Entry319].self, from: Data(contentsOf: url))
        #expect(downgraded.map(\.medicationId) == ["med-1", "med-2"])

        #expect(ledger.settleOwnWrite(writeKey: "key-1", landed: false))
        #expect(ledger.read().map(\.medicationId) == ["med-1"])
        #expect(!ledger.settleOwnWrite(writeKey: "key-1", landed: false), "an unknown key changes nothing")
    }

    // MARK: - Alex's decision: neutral instead of overdue

    @Test("hold over, no server answer: the open dose is neutral and tappable with 'As of', never overdue")
    func unansweredStateIsNeutralNotOverdue() async throws {
        let slot = Self.slot()
        let world = try makeWorld(online: false, slot: slot)
        defer { world.cleanUp() }
        world.api.todayFails = true
        let cachedAt = Date.now.addingTimeInterval(-2 * 60 * 60)
        let key = CacheKey.medicationsTodayIntakes(day: MedicationDayKey.string(timeZone: world.makeStore().profileTimeZone))
        try await world.cache.write(key, payload: JSONEncoder.hlDefault.encode([Self.pending(at: slot)]), at: cachedAt)
        let store = world.makeStore(reachable: false)

        await store.load()

        #expect(store.todayIntakes.first?.status == .pending)
        #expect(!store.isDoseStateUnconfirmed, "the dose stays tappable")
        let label = try #require(store.doseStateAsOfLabel, "the unanswered state names its age")
        #expect(label == String(localized: "med.doseState.asOf \(HLTimeFormat.time(cachedAt))"))
        // The ring line carries the age and drops the overdue suffix.
        let line = ComplianceRingCard.subtitleText("1 still open", overdue: true, asOf: label)
        #expect(line == "1 still open, " + label)
        #expect(ComplianceRingCard.subtitleText("1 still open", overdue: true, asOf: nil) == "1 still open,")

        // The server answers: accents are back.
        store.noteFreshTodayIntakes(now: .now)
        #expect(store.doseStateAsOfLabel == nil)
    }
}
