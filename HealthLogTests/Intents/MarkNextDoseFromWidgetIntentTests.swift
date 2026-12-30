import AppIntents
import Foundation
@testable import HealthLog
import Testing

/// Coverage for the Home-screen next-dose
/// widget's two-step "Genommen" confirm.
///
/// Two load-bearing contracts, mirrored from the Live Activity:
///   1. ``WidgetPendingConfirmStore`` arm → armed → stale-revert state machine.
///   2. The intent's FIRST tap NEVER writes (only arms); the SECOND tap
///      (armed marker present) records the intake against the slot instant.
///
/// The widget intent resolves its repository stack via
/// `IntentDependencies.resolve()`, which we override with a stub `APIClient`
/// + in-memory Outbox so `perform()` runs the REAL `recordFromReminder`
/// write path without touching the network or the live Keychain.
/// One after the other: every test sets the same static overrides.
@Suite("Widget next-dose two-step confirm", .serialized)
@MainActor
struct MarkNextDoseFromWidgetIntentTests {
    /// A dose that is due when the tap comes: its time passed a while ago, on
    /// the second. Server 1.49.0 files a tap on a dose more than six hours
    /// ahead as an extra dose over another route; these tests are about a tap
    /// on the dose the widget shows as due.
    private static func dueSlot() -> Date {
        Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 1000).rounded(.down))
    }

    // MARK: - Harness

    private func installOverride(
        signedIn: Bool,
        apiBehaviour: IntentStubAPIClient.Behaviour
    ) throws -> (api: IntentStubAPIClient, outbox: OutboxQueue) {
        let keychain = InMemoryKeychain()
        if signedIn {
            try keychain.setString("test-bearer", forKey: KeychainKey.authToken)
        }
        let api = IntentStubAPIClient(behaviour: apiBehaviour)
        let outbox = try OutboxQueue(inMemory: true)
        IntentDependencies.testOverride = IntentDependencies.Resolved(
            keychain: keychain,
            api: api,
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox)
        )
        return (api, outbox)
    }

    private func clearOverride() {
        IntentDependencies.testOverride = nil
        MarkNextDoseFromWidgetIntent.pendingStoreOverride = nil
        MarkNextDoseFromWidgetIntent.externalTakeLogOverride = nil
    }

    /// A pending-confirm store backed by a throwaway temp file so each test
    /// runs isolated (never the live App Group container).
    private func tempPendingStore() -> (store: WidgetPendingConfirmStore, url: URL) {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("pending-confirm-\(UUID().uuidString).json")
        return (WidgetPendingConfirmStore(url: url), url)
    }

    // MARK: - Store state machine

    @Test("arm then read returns the marker for the same medication")
    func storeArmAndRead() throws {
        let (store, url) = tempPendingStore()
        defer { try? FileManager.default.removeItem(at: url) }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let slot = Date(timeIntervalSince1970: 1_799_999_000)
        try store.arm(medicationId: "med-1", scheduledFor: slot, now: now)

        #expect(store.armed(for: "med-1", now: now))
        #expect(store.armed(for: "med-2", now: now) == false)
        #expect(store.read(now: now)?.scheduledAt == slot)
    }

    @Test("a marker older than the confirm window reads as absent (auto-revert)")
    func storeStaleReverts() throws {
        let (store, url) = tempPendingStore()
        defer { try? FileManager.default.removeItem(at: url) }

        let armedAt = Date(timeIntervalSince1970: 1_800_000_000)
        try store.arm(medicationId: "med-1", scheduledFor: armedAt, now: armedAt)

        // Just past the window → stale → treated as not armed.
        let later = armedAt.addingTimeInterval(WidgetPendingConfirmStore.pendingConfirmWindow + 0.1)
        #expect(store.armed(for: "med-1", now: later) == false)
        #expect(store.read(now: later) == nil)
    }

    @Test("clear removes the marker")
    func storeClear() throws {
        let (store, url) = tempPendingStore()
        defer { try? FileManager.default.removeItem(at: url) }

        try store.arm(medicationId: "med-1", scheduledFor: .now)
        store.clear()
        #expect(store.read() == nil)
    }

    // MARK: - Intent: one tap (#188 (7))

    @Test("A single tap records the intake, clears a legacy marker and offers undo")
    func singleTapRecords() async throws {
        let (api, outbox) = try installOverride(signedIn: true, apiBehaviour: .succeed)
        let (store, url) = tempPendingStore()
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("ext-\(UUID().uuidString).json")
        MarkNextDoseFromWidgetIntent.pendingStoreOverride = store
        MarkNextDoseFromWidgetIntent.externalTakeLogOverride = ExternalTakeLog(url: logURL)
        defer {
            clearOverride()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: logURL)
        }

        let slot = Self.dueSlot()
        // Update path: an older build armed the confirm.
        try store.arm(medicationId: "med-1", scheduledFor: slot)
        _ = try await MarkNextDoseFromWidgetIntent(
            medicationId: "med-1",
            medicationName: "Vitamin D",
            scheduledForEpoch: slot.timeIntervalSince1970
        ).perform()

        #expect(await api.sentPaths == ["/api/medications/intake/bulk"])
        #expect(store.read() == nil)
        #expect(await outbox.snapshot.isEmpty)
        let logged = ExternalTakeLog(url: logURL).read()
        #expect(logged.map(\.medicationId) == ["med-1"])
        #expect(logged.first?.source == .widget)
        #expect(logged.first?.scheduledFor == slot)
        // R1 (1): bound to the row the server wrote and the tap's own key.
        #expect(logged.first?.rowID == "i-1")
        #expect(logged.first?.idempotencyKey?.isEmpty == false)
    }

    @Test("R1 (1): a slot the pill box took already is not offered for undo")
    func alreadyTakenOffersNoUndo() async throws {
        let (api, outbox) = try installOverride(signedIn: true, apiBehaviour: .alreadyTaken)
        let (store, url) = tempPendingStore()
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("ext-\(UUID().uuidString).json")
        MarkNextDoseFromWidgetIntent.pendingStoreOverride = store
        MarkNextDoseFromWidgetIntent.externalTakeLogOverride = ExternalTakeLog(url: logURL)
        defer {
            clearOverride()
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: logURL)
        }

        let slot = Self.dueSlot()
        _ = try await MarkNextDoseFromWidgetIntent(
            medicationId: "med-1",
            medicationName: "Vitamin D",
            scheduledForEpoch: slot.timeIntervalSince1970
        ).perform()

        #expect(await api.sentPaths == ["/api/medications/intake/bulk"])
        #expect(await outbox.snapshot.isEmpty)
        // Before the fix the take was noted and the undo matched the pill
        // box's row by slot alone.
        #expect(ExternalTakeLog(url: logURL).read().isEmpty)
    }

    @Test("signed out → never writes and offers no undo")
    func signedOutNeverWrites() async throws {
        let (api, outbox) = try installOverride(signedIn: false, apiBehaviour: .succeed)
        let (store, url) = tempPendingStore()
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("ext-\(UUID().uuidString).json")
        MarkNextDoseFromWidgetIntent.pendingStoreOverride = store
        MarkNextDoseFromWidgetIntent.externalTakeLogOverride = ExternalTakeLog(url: logURL)
        defer {
            clearOverride()
            try? FileManager.default.removeItem(at: url)
        }

        let slot = Self.dueSlot()
        _ = try await MarkNextDoseFromWidgetIntent(
            medicationId: "med-1",
            medicationName: "Vitamin D",
            scheduledForEpoch: slot.timeIntervalSince1970
        ).perform()

        #expect(await api.sentPaths.isEmpty)
        #expect(await outbox.snapshot.isEmpty)
        #expect(ExternalTakeLog(url: logURL).read().isEmpty)
    }
}

// MARK: - Stub APIClient

/// Records the paths it was asked to POST + replays a canned outcome —
/// self-contained so this suite stays independent of the sibling
/// `HealthLogIntentsTests` stub. `.offline` throws a retriable `HLError` so
/// the repo routes the write to the Outbox.
private actor IntentStubAPIClient: APIClientProtocol {
    enum Behaviour {
        case succeed
        case offline
        case alreadyTaken
    }

    private let behaviour: Behaviour
    private(set) var sentPaths: [String] = []

    init(behaviour: Behaviour) {
        self.behaviour = behaviour
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        sentPaths.append(request.path)
        switch behaviour {
        case .offline:
            throw HLError.offline
        case .succeed:
            let json = """
            {"processed":1,"inserted":1,"duplicates":0,"entries":[{"index":0,"status":"taken","id":"i-1","reason":null}]}
            """
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        case .alreadyTaken:
            let json = """
            {"processed":1,"inserted":0,"duplicates":0,"entries":[{"index":0,"status":"alreadyTaken",\
            "intake":{"id":"box-row","syncVersion":4},"takenAt":"2027-01-15T07:12:00Z","takenVia":"INTEGRATION"}]}
            """
            return try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
        }
    }

    func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
        sentPaths.append(request.path)
        if case .offline = behaviour { throw HLError.offline }
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.unknown("download not stubbed")
    }
}
