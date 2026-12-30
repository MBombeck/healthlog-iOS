import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Bughunt #9: "Alle Messungen" reloaded on `store.recent.count`, which moves
/// with the optimistic change, before the DELETE or POST went out. The reload
/// read the cache from before the write, so a deleted reading came back (and a
/// second delete ran into a 404) and a new one was missing. The list now
/// reloads on ``MeasurementsStore/settledWrites``, which moves only once the
/// server has the change, and keeps its own removal for a delete the outbox
/// will replay.
@MainActor
@Suite("MeasurementsStore — settled writes drive the list reload", .serialized, .mockURLSession)
struct MeasurementsStoreSettledWritesTests {
    /// Holds the DELETE on the wire until the test lets it go.
    private final class WireGate: @unchecked Sendable {
        private let lock = NSLock()
        private var reached = false
        let release = DispatchSemaphore(value: 0)

        var seen: Bool {
            lock.withLock { reached }
        }

        func arrive() {
            lock.withLock { reached = true }
        }
    }

    private func makeAPI() -> APIClient {
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.5.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
    }

    private nonisolated static func response(_ code: Int, request: URLRequest) -> HTTPURLResponse {
        HTTPURLResponse(
            url: request.url!,
            statusCode: code,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
    }

    private func makeStore() throws -> MeasurementsStore {
        let repo = try MeasurementsRepository(api: makeAPI(), outbox: OutboxQueue(inMemory: true))
        return MeasurementsStore(repo: repo, undoCoordinator: UndoCoordinator())
    }

    private func seedOneWeight(store: MeasurementsStore, id: String) async {
        MockURLProtocol.install { req in
            if req.url?.path.contains("/series") == true {
                return (Self.response(200, request: req), Data(#"{"data":{"points":[]}}"#.utf8))
            }
            let body = """
            {"data":{"measurements":[{"id":"\(id)","type":"WEIGHT",\
            "value":72.4,"measuredAt":"2023-11-14T22:13:20Z"}]}}
            """
            return (Self.response(200, request: req), Data(body.utf8))
        }
        await store.load()
    }

    @Test("the optimistic removal does not count; the landed delete does")
    func deleteSettlesAfterTheServerAnswered() async throws {
        let store = try makeStore()
        await seedOneWeight(store: store, id: "m-1")
        let row = try #require(store.recent.first { $0.id == "m-1" })
        let before = store.settledWrites
        let gate = WireGate()
        MockURLProtocol.install { req in
            if req.httpMethod == "DELETE" {
                gate.arrive()
                gate.release.wait()
            }
            return (Self.response(200, request: req), Data("{}".utf8))
        }

        let delete = Task { await store.delete(row) }
        for _ in 0 ..< 600 where !gate.seen {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(gate.seen, "the DELETE reached the wire")
        #expect(!store.recent.contains { $0.id == "m-1" }, "the optimistic removal already happened")
        #expect(store.settledWrites == before, "a reload now would read the cache from before the delete")

        gate.release.signal()
        #expect(await delete.value)
        #expect(store.settledWrites == before + 1, "the landed delete lets the list read anew")
    }

    @Test("a delete the outbox keeps does not settle, and the list keeps its removal")
    func queuedDeleteDoesNotSettle() async throws {
        let store = try makeStore()
        await seedOneWeight(store: store, id: "m-2")
        let row = try #require(store.recent.first { $0.id == "m-2" })
        let before = store.settledWrites
        MockURLProtocol.install { req in
            (Self.response(503, request: req), Data(#"{"error":"unavailable"}"#.utf8))
        }

        let ok = await store.delete(row)

        #expect(!ok)
        #expect(!store.recent.contains { $0.id == "m-2" }, "the store keeps the queued removal")
        #expect(store.settledWrites == before)
        #expect(!MeasurementListScreen.storeRolledBack(store.error), "the list must not bring the row back")
    }

    /// #294: the row on screen is the reading itself with the change on it.
    @Test("an edit the outbox keeps changes the value and nothing the server added")
    func queuedEditKeepsTheReading() async throws {
        let store = try makeStore()
        var row = HealthLog.Measurement(
            id: "m-4", kind: .weight, recordedAt: Date(timeIntervalSince1970: 1_700_000_000),
            value: .scalar(72.4), note: "before", source: .appleHealth, externalUUID: "hk-4"
        )
        row.sleepSplit = SleepNightSplit(mainAsleepMinutes: 400, napCount: 1, napAsleepMinutes: 30)
        row.appleHealthMirror = true
        row.timeZone = "Asia/Kolkata"
        row.origin = ReadingOrigin(source: .appleHealth, sourceVersion: "Watch7,1", recordingMethod: "AUTOMATIC")
        store.recent = [row]
        MockURLProtocol.install { req in
            (Self.response(503, request: req), Data(#"{"error":"unavailable"}"#.utf8))
        }

        let ok = await store.update(row, value: .scalar(71), recordedAt: row.recordedAt, note: "after")

        #expect(!ok)
        var expected = row
        expected.value = .scalar(71)
        expected.note = "after"
        #expect(store.recent == [expected])
    }

    @Test("a refused delete rolls back in the store and in the list")
    func refusedDeleteRollsBack() async throws {
        let store = try makeStore()
        await seedOneWeight(store: store, id: "m-3")
        let row = try #require(store.recent.first { $0.id == "m-3" })
        let before = store.settledWrites
        MockURLProtocol.install { req in
            (Self.response(404, request: req), Data(#"{"error":"not found"}"#.utf8))
        }

        let ok = await store.delete(row)

        #expect(!ok)
        #expect(store.recent.contains { $0.id == "m-3" })
        #expect(store.settledWrites == before)
        #expect(MeasurementListScreen.storeRolledBack(store.error))
    }

    @Test("a capture settles once the server saved it")
    func captureSettles() async throws {
        let store = try makeStore()
        let before = store.settledWrites
        MockURLProtocol.install { req in
            let body = """
            {"data":{"id":"m-new","type":"WEIGHT","value":71.0,\
            "measuredAt":"2023-11-14T22:13:20Z"}}
            """
            return (Self.response(200, request: req), Data(body.utf8))
        }

        let outcome = await store.captureReturningOutcome(kind: .weight, value: .scalar(71), note: nil)

        #expect(outcome == .success)
        #expect(store.settledWrites == before + 1)
    }

    @Test("what the list reads off a failed delete")
    func rolledBackReading() {
        #expect(MeasurementListScreen.storeRolledBack(nil))
        #expect(MeasurementListScreen.storeRolledBack(.server(status: 404, code: nil, message: "")))
        #expect(!MeasurementListScreen.storeRolledBack(.offline))
        #expect(!MeasurementListScreen.storeRolledBack(.server(status: 503, code: nil, message: "")))
    }
}

// swiftlint:enable force_unwrapping
