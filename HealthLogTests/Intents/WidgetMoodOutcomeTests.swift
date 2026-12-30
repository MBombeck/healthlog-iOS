import Foundation
@testable import HealthLog
import Testing

/// **Bughunt 5, M12 — a tap on a mood-widget face shows its result.**
///
/// The widget reads only the snapshot the app writes, so after a tap it kept
/// asking "How are you?" and invited a second entry. ``LogMoodIntent`` now
/// leaves a ``WidgetMoodOutcomeStore`` marker that the provider lays over the
/// snapshot.
@Suite("Bughunt 5 — mood widget tap outcome (M12)", .serialized)
@MainActor
struct WidgetMoodOutcomeTests {
    static let snapshotAt = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> WidgetMoodOutcomeStore {
        WidgetMoodOutcomeStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent("mood-outcome-\(UUID().uuidString).json"))
    }

    private func install(signedIn: Bool) throws {
        let keychain = InMemoryKeychain()
        if signedIn { try keychain.setString("test-bearer", forKey: KeychainKey.authToken) }
        let api = OfflineMoodAPIClient()
        let outbox = try OutboxQueue(inMemory: true)
        IntentDependencies.testOverride = IntentDependencies.Resolved(
            keychain: keychain,
            api: api,
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox)
        )
    }

    private func teardown() {
        IntentDependencies.testOverride = nil
        LogMoodIntent.outcomeStoreOverride = nil
        LogMoodIntent.reloadOverride = nil
    }

    @Test("a tap redraws the mood widget and My overview, saved or not", arguments: [true, false])
    func tapReloadsBothWidgets(signedIn: Bool) async throws {
        try install(signedIn: signedIn)
        defer { teardown() }
        let store = makeStore()
        LogMoodIntent.outcomeStoreOverride = store
        var reloaded: [String] = []
        LogMoodIntent.reloadOverride = { kind in
            #expect(store.read() != nil, "the widgets were redrawn before the outcome was written")
            reloaded.append(kind)
        }

        let intent = LogMoodIntent()
        intent.level = MoodLevelAppEnum(score: 4)
        _ = try await intent.perform()

        #expect(reloaded == [WidgetKind.mood, WidgetKind.overview, WidgetKind.latestMeasurement])
    }

    @Test("a tap that went to the outbox: the provider entry carries the tapped mood as logged today")
    func queuedTapShowsMood() async throws {
        try install(signedIn: true)
        defer { teardown() }
        let store = makeStore()
        LogMoodIntent.outcomeStoreOverride = store

        let intent = LogMoodIntent()
        intent.level = MoodLevelAppEnum(score: 4)
        _ = try await intent.perform()

        let outcome = try #require(store.read())
        #expect(outcome.kind == .queued)
        let applied = store.applied(to: nil, snapshotGeneratedAt: outcome.at.addingTimeInterval(-3600), now: outcome.at)
        #expect(applied.recentMood?.score == 4)
        #expect(applied.recentMood?.isToday(now: outcome.at) == true)
        #expect(!applied.notSaved)
    }

    @Test("a tap while signed out saves nothing and says so")
    func signedOutTapSaysNotSaved() async throws {
        try install(signedIn: false)
        defer { teardown() }
        let store = makeStore()
        LogMoodIntent.outcomeStoreOverride = store

        let intent = LogMoodIntent()
        intent.level = MoodLevelAppEnum(score: 2)
        _ = try await intent.perform()

        let outcome = try #require(store.read())
        #expect(outcome.kind == .notSaved)
        let applied = store.applied(to: nil, snapshotGeneratedAt: outcome.at.addingTimeInterval(-60), now: outcome.at)
        #expect(applied.recentMood == nil)
        #expect(applied.notSaved)
    }

    @Test("a newer snapshot is the app's answer and wins over the marker")
    func newerSnapshotWins() {
        let tap = WidgetMoodOutcomeStore.Outcome(score: 5, kind: .recorded, at: Self.snapshotAt)
        let served = WidgetSnapshot.RecentMood(score: 3, loggedAt: Self.snapshotAt.addingTimeInterval(60))
        let applied = WidgetMoodOutcomeStore.apply(
            tap, to: served, snapshotGeneratedAt: Self.snapshotAt.addingTimeInterval(120),
            now: Self.snapshotAt.addingTimeInterval(180)
        )
        #expect(applied.recentMood == served)
        #expect(!applied.notSaved)
    }

    @Test("a not-saved note fades after its window")
    func notSavedFades() {
        let tap = WidgetMoodOutcomeStore.Outcome(score: 1, kind: .notSaved, at: Self.snapshotAt)
        let late = WidgetMoodOutcomeStore.apply(
            tap, to: nil, snapshotGeneratedAt: Self.snapshotAt.addingTimeInterval(-10),
            now: Self.snapshotAt.addingTimeInterval(WidgetDoseOutcomeStore.notSavedWindow + 1)
        )
        #expect(!late.notSaved)
    }
}

/// Every request fails as offline, so a mood log lands in the outbox.
private actor OfflineMoodAPIClient: APIClientProtocol {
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
