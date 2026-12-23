import Foundation
@testable import HealthLog
import SwiftUI
import Testing

// swiftlint:disable force_unwrapping

/// Server 1.51.0 (#217): delete a workout of any source, and treat
/// `skipped` + `deleted_in_healthlog` on the workout batch as final.
@Suite("Workout delete — server 1.51", .serialized, .mockURLSession)
struct WorkoutDeleteTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.1",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private func makeRepo() throws -> WorkoutsRepository {
        try WorkoutsRepository(api: makeAPI(), outbox: OutboxQueue(inMemory: true))
    }

    // MARK: - Who sees Delete

    @Test("A 1.50 server, or an unknown one, offers no Delete")
    func olderServerOffersNothing() {
        #expect(!WorkoutDeletePolicy.isOffered(access: .ownerOnly, serverVersion: nil))
        #expect(!WorkoutDeletePolicy.isOffered(access: .ownerOnly, serverVersion: "1.50.4"))
        #expect(!WorkoutDeletePolicy.isOffered(access: nil, serverVersion: "1.50.0"))
    }

    @Test("From 1.51 the owner gets Delete, a delegate's view of another record does not")
    func ownerOnly() throws {
        #expect(WorkoutDeletePolicy.isOffered(access: .ownerOnly, serverVersion: "1.51.0"))
        #expect(WorkoutDeletePolicy.isOffered(access: nil, serverVersion: "1.52.1"))
        let manager = try JSONDecoder().decode(
            AccountAccessEntry.self,
            from: Data(
                #"{"accountId":"c","username":"m","level":"manage","recordKind":"managed","sections":null,"canWrite":true}"#
                    .utf8
            )
        )
        let delegate = AccountAccess(accounts: [manager], active: manager, recordKind: .managed, canSwitch: true)
        #expect(!WorkoutDeletePolicy.isOffered(access: delegate, serverVersion: "1.51.0"))
    }

    @Test("The question names Apple Health only for a workout from there")
    func messageNamesAppleHealth() {
        #expect(WorkoutDeletePolicy.messageKey(source: "APPLE_HEALTH") == LocalizedStringKey("workouts.delete.message.appleHealth"))
        #expect(WorkoutDeletePolicy.messageKey(source: "GARMIN") == LocalizedStringKey("workouts.delete.message"))
        #expect(WorkoutDeletePolicy.messageKey(source: "MANUAL") == LocalizedStringKey("workouts.delete.message"))
    }

    // MARK: - Wire

    @Test("DELETE /api/workouts/{id}; a 404 counts as deleted")
    func deleteRoute() async throws {
        let seen = SeenDeleteRequests()
        MockURLProtocol.install { req in
            seen.record("\(req.httpMethod ?? "") \(req.url?.path ?? "")")
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        try await makeRepo().deleteWorkout(id: "w-1")
        #expect(seen.all() == ["DELETE /api/workouts/w-1"])
    }

    @Test("An older server's 409 workout.delete.synced_source is recognised")
    func syncedSourceRefusal() async throws {
        let repo = try makeRepo()
        MockURLProtocol.install { req in
            let body = Data(#"{"data":null,"error":"Synced","meta":{"errorCode":"workout.delete.synced_source"}}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 409, httpVersion: nil, headerFields: nil)!, body)
        }
        do {
            try await repo.deleteWorkout(id: "w-2")
            Issue.record("a 409 must throw")
        } catch {
            #expect(WorkoutsRepository.isSyncedSourceRefusal(error))
        }
        #expect(!WorkoutsRepository.isSyncedSourceRefusal(HLError.server(status: 409, code: "other", message: "")))
    }

    // MARK: - Batch

    @Test("skipped + deleted_in_healthlog settles the batch, so the outbox drops it")
    func deletedInHealthLogIsFinal() throws {
        let response = WorkoutBatchResponseDTO(processed: 2, inserted: 1, duplicates: 0, entries: [
            .init(index: 0, status: .inserted),
            .init(index: 1, status: .skipped, reason: "deleted_in_healthlog")
        ])
        try WorkoutBatchAcceptance.validate(postedCount: 2, response: response)
    }

    @Test("Any other skip still holds the batch, as before")
    func otherSkipStillRejects() {
        let response = WorkoutBatchResponseDTO(processed: 1, inserted: 0, duplicates: 0, entries: [
            .init(index: 0, status: .skipped, reason: "invalid")
        ])
        #expect(throws: WorkoutBatchAcceptanceError.self) {
            try WorkoutBatchAcceptance.validate(postedCount: 1, response: response)
        }
        let noReason = WorkoutBatchResponseDTO(processed: 1, inserted: 0, duplicates: 0, entries: [
            .init(index: 0, status: .skipped)
        ])
        #expect(throws: WorkoutBatchAcceptanceError.self) {
            try WorkoutBatchAcceptance.validate(postedCount: 1, response: noReason)
        }
    }
}

private final class SeenDeleteRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func record(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append(line)
    }

    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

// swiftlint:enable force_unwrapping
