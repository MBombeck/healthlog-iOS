import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Allergies and family history have no restore route, so their stores send
/// the deletion only once the undo hint is gone. The two waited on a clock of
/// their own: with the hint standing longer for VoiceOver, the request would
/// have gone out while "Undo" was still on offer, and an undo would only have
/// brought the row back on screen.
@MainActor
@Suite("A deferred deletion waits as long as its undo hint", .serialized, .mockURLSession)
struct DeferredDeleteWindowTests {
    private final class Requests: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var deletes: Int {
            lock.withLock { count }
        }

        func note(_ request: URLRequest) {
            guard request.httpMethod == "DELETE" else { return }
            lock.withLock { count += 1 }
        }
    }

    private static let asked: TimeInterval = 0.05
    private static let spoken: TimeInterval = 1.5

    private func makeAPI(_ requests: Requests) throws -> APIClient {
        MockURLProtocol.install { request in
            requests.note(request)
            let row = #"{"id":"r1","substance":"Penicillin","relationship":"MOTHER","condition":"Diabetes"}"#
            let body = #"{"data":[\#(row)],"error":null}"#
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let environment = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.25.0",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try keychain.setString("token", forKey: KeychainKey.authToken)
        return APIClient(environment: environment, keychain: keychain, sessionConfiguration: .mock())
    }

    private var speaking: UndoCoordinator {
        UndoCoordinator(spokenWindow: Self.spoken, isVoiceOverRunning: { true }, announce: { _ in })
    }

    @Test("An allergy undone after the short window never reaches the server")
    func allergy() async throws {
        let requests = Requests()
        let api = try makeAPI(requests)
        let undo = speaking
        let store = try AllergiesStore(
            repository: AllergiesRepository(api: api, outbox: OutboxQueue(inMemory: true)), undo: undo, undoWindow: Self.asked
        )
        await store.load()
        let record = try #require(store.records.first)
        store.delete(record, undoMessage: "removed")
        #expect(
            await stays(for: .seconds(Self.asked * 6)) { requests.deletes == 0 },
            "the deletion went out while the hint still offered undo"
        )
        await undo.performUndo()
        #expect(await stays(for: .seconds(Self.spoken + 0.3)) { requests.deletes == 0 })
        #expect(store.records.contains { $0.id == record.id })
    }

    @Test("A family history entry undone after the short window never reaches the server")
    func familyHistory() async throws {
        let requests = Requests()
        let api = try makeAPI(requests)
        let undo = speaking
        let store = try FamilyHistoryStore(
            repository: FamilyHistoryRepository(api: api, outbox: OutboxQueue(inMemory: true)), undo: undo, undoWindow: Self.asked
        )
        await store.load()
        let record = try #require(store.records.first)
        store.delete(record, undoMessage: "removed")
        #expect(
            await stays(for: .seconds(Self.asked * 6)) { requests.deletes == 0 },
            "the deletion went out while the hint still offered undo"
        )
        await undo.performUndo()
        #expect(await stays(for: .seconds(Self.spoken + 0.3)) { requests.deletes == 0 })
        #expect(store.records.contains { $0.id == record.id })
    }
}
