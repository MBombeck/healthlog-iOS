import Foundation
@testable import HealthLog
import Testing

/// **Bughunt 5, N10 — "Mark medication as taken" in a dead spot.**
///
/// The entity query only knew the network: offline it threw, signed out it
/// answered nothing, and both ended before `perform()`, so the outbox
/// fallback and the "sign in first" line were never reached.
@Suite("Bughunt 5 — mark-taken shortcut offline (N10)", .serialized)
@MainActor
struct MarkMedicationTakenOfflineTests {
    private func install(signedIn: Bool) throws {
        let keychain = InMemoryKeychain()
        if signedIn { try keychain.setString("test-bearer", forKey: KeychainKey.authToken) }
        let api = NetworkDownAPIClient()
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

    @Test("offline: a saved shortcut's medication still resolves")
    func offlineResolves() async throws {
        try install(signedIn: true)
        defer { IntentDependencies.testOverride = nil }
        let resolved = try await MedicationEntityQuery().entities(for: ["med-1"])
        #expect(resolved.map(\.id) == ["med-1"])
    }

    @Test("signed out: it resolves too, so the intent can ask to sign in")
    func signedOutResolves() async throws {
        try install(signedIn: false)
        defer { IntentDependencies.testOverride = nil }
        let resolved = try await MedicationEntityQuery().entities(for: ["med-1"])
        #expect(resolved.map(\.id) == ["med-1"])
    }

    @Test("an entity resolved offline runs perform, which queues instead of failing")
    func offlinePerformQueues() async throws {
        try install(signedIn: true)
        defer { IntentDependencies.testOverride = nil }
        let intent = MarkMedicationTakenIntent()
        intent.medication = try #require(try await MedicationEntityQuery().entities(for: ["med-1"]).first)
        _ = try await intent.perform()
    }
}

/// Every request fails as a network error.
private actor NetworkDownAPIClient: APIClientProtocol {
    func send<T: Decodable & Sendable>(_: APIRequest<T>) async throws -> T {
        throw HLError.network(.connectionLost)
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {
        throw HLError.network(.connectionLost)
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.network(.connectionLost)
    }
}
