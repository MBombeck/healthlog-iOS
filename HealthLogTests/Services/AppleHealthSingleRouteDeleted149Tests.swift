#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import os
    import Testing

    // swiftlint:disable force_unwrapping

    /// Server 1.49.0 (#191): a single-entry route with an `externalId`
    /// answers `410` + `meta.reason == "deleted_in_healthlog"` when the person
    /// deleted that entry in HealthLog. Nothing is written and every repeat
    /// gets the same answer.
    ///
    /// Up to build 321 the replay kept such a row as a dead-letter and counted
    /// it as a write that did not make it. It is final and nobody's failure:
    /// the row goes, with no dead-letter, no discard notice and no register
    /// row.
    @Suite("1.49.0 single routes — 410 deleted_in_healthlog is final", .serialized, .mockURLSession)
    struct SingleRouteDeletedInHealthLogTests {
        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "322"
        )

        private static func makeAPI() -> APIClient {
            let keychain = InMemoryKeychain()
            try? keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try? keychain.setString("account-a", forKey: KeychainKey.userID)
            return APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
        }

        private static func gone(_ meta: String) -> MockURLProtocol.Handler {
            respond(status: 410, #"{"data":null,"error":"Gone","meta":\#(meta)}"#)
        }

        private static func respond(status: Int, _ json: String) -> MockURLProtocol.Handler {
            { req in
                let response = HTTPURLResponse(
                    url: req.url!,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(json.utf8))
            }
        }

        private static let moodDeleted =
            #"{"errorCode":"mood.deleted_in_healthlog","reason":"deleted_in_healthlog","id":"mood-1"}"#

        private static func error(for handler: @escaping MockURLProtocol.Handler) async -> HLError? {
            MockURLProtocol.install(handler)
            let request: APIRequest<CycleBulkResponse> = .get("/api/anything")
            do {
                _ = try await makeAPI().send(request)
                return nil
            } catch {
                return error as? HLError
            }
        }

        // MARK: - The check

        @Test("the four routes' answers are recognised by status and reason", arguments: [
            "mood.deleted_in_healthlog",
            "measurement.deleted_in_healthlog",
            "cycle.day-log.deleted_in_healthlog",
            "anamnesis.auditC.deleted_in_healthlog"
        ])
        func recognised(code: String) async throws {
            let meta = #"{"errorCode":"\#(code)","reason":"deleted_in_healthlog","id":"row-1"}"#
            let error = try #require(await Self.error(for: Self.gone(meta)))
            #expect(error.isDeletedInHealthLog)
            #expect(error == .server(status: 410, code: code, message: "Gone"), "the route's own code is kept")
            #expect(!error.shouldPersistToOutbox, "never queued for another try")
        }

        @Test("the reason decides, not the spelling of a code")
        func reasonDecides() async throws {
            let otherCode = #"{"errorCode":"some.future.code","reason":"deleted_in_healthlog","id":"row-1"}"#
            #expect(try #require(await Self.error(for: Self.gone(otherCode))).isDeletedInHealthLog)
            let noCode = #"{"reason":"deleted_in_healthlog","id":"row-1"}"#
            #expect(try #require(await Self.error(for: Self.gone(noCode))).isDeletedInHealthLog)
        }

        @Test("another 410, and the reason on another status, are not this answer")
        func otherAnswersAreNot() async throws {
            let otherGone = #"{"errorCode":"glp1.doseChange.deleted"}"#
            #expect(try #require(await Self.error(for: Self.gone(otherGone))).isDeletedInHealthLog == false)
            let otherReason = #"{"errorCode":"mood.gone","reason":"expired"}"#
            #expect(try #require(await Self.error(for: Self.gone(otherReason))).isDeletedInHealthLog == false)
            let conflict = Self.respond(
                status: 409,
                #"{"data":null,"error":"Conflict","meta":{"errorCode":"x.conflict","reason":"deleted_in_healthlog"}}"#
            )
            #expect(try #require(await Self.error(for: conflict)).isDeletedInHealthLog == false)
            #expect(!HLError.server(status: 410, code: nil, message: "Gone").isDeletedInHealthLog)
        }

        // MARK: - The outbox

        private static func queuedMood(_ outbox: OutboxQueue) async throws {
            var entry = MoodEntry(id: "local-mood-1", recordedAt: Date(timeIntervalSince1970: 1_788_000_000), score: 4)
            entry.externalId = "8AD2A9CB-3F0C-4E4D-9C1E-4B7E2A1D6F30"
            try await outbox.enqueue(
                .init(kind: .logMood, payload: JSONEncoder.hlDefault.encode(entry), idempotencyKey: "g-a-mood-1")
            )
        }

        private static func makeReplay(outbox: OutboxQueue, discards: C4Discards) -> OutboxReplayService {
            let api = makeAPI()
            return OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                moodRepo: MoodRepository(api: api, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
                currentUserProvider: { nil },
                attemptBackoff: 0,
                onDiscarded: { notices in discards.add(notices) }
            )
        }

        @Test("a mood build 321 left in the outbox goes with its next replay: no dead-letter, no discard notice")
        func queuedMoodLeavesTheOutbox() async throws {
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { nil })
            try await Self.queuedMood(outbox)
            let discards = C4Discards()
            let posts = OSAllocatedUnfairLock(initialState: 0)
            let gone = Self.gone(Self.moodDeleted)
            MockURLProtocol.install { req in
                posts.withLock { $0 += 1 }
                return try gone(req)
            }
            let replay = Self.makeReplay(outbox: outbox, discards: discards)

            await replay.runOnce()

            #expect(await outbox.snapshot.isEmpty, "the row is done")
            #expect(await outbox.deadLetterCount == 0, "not kept as a write that did not make it")
            #expect(discards.all.isEmpty, "and not reported as one")
            #expect(posts.withLock { $0 } == 1)

            await replay.runOnce()
            #expect(posts.withLock { $0 } == 1, "nothing is sent again")
        }

        @Test("any other refusal of the same row is still kept as a dead-letter and reported")
        func otherRefusalStillDeadLetters() async throws {
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { nil })
            try await Self.queuedMood(outbox)
            let discards = C4Discards()
            MockURLProtocol.install(Self.gone(#"{"errorCode":"mood.gone","reason":"expired"}"#))

            await Self.makeReplay(outbox: outbox, discards: discards).runOnce()

            #expect(await outbox.deadLetterCount == 1)
            #expect(discards.all.map(\.reason) == [.serverRejected])
        }

        // MARK: - State of Mind, live

        @Test("a State of Mind sample deleted in HealthLog is passed: anchor moves, nothing queued, nothing registered")
        func liveStateOfMindIsPassed() async throws {
            let harness = try ModuleGateHarness()
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            let posts = OSAllocatedUnfairLock(initialState: 0)
            let gone = Self.gone(Self.moodDeleted)
            MockURLProtocol.install { req in
                posts.withLock { $0 += 1 }
                return try gone(req)
            }
            let sample = HKStateOfMind(
                date: Date(timeIntervalSince1970: 1_788_000_000),
                kind: .momentaryEmotion,
                valence: 0.5,
                labels: [],
                associations: []
            )

            let page = await HealthKitSkippedRowRegister.$bound.withValue(register) {
                await harness.importer.consume([sample], requiring: harness.lease)
            }

            #expect(HealthSyncCursorPolicy.installed.decide(page) == .commit)
            #expect(!page.durableRetryPersisted)
            #expect(await harness.outbox.snapshot.isEmpty)
            #expect(await register.count(ownerID: harness.lease.ownerID) == 0)
            #expect(posts.withLock { $0 } == 1)
            let refusal = MoodWriteOutcome.rejected(.server(status: 410, code: "mood.deleted_in_healthlog", message: "Gone"))
            #expect(MoodStateOfMindImporter.classification(of: refusal) == .terminalAccepted)
        }
    }

    // swiftlint:enable force_unwrapping
#endif
