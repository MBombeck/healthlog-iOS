#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import os
    import Testing

    // swiftlint:disable force_unwrapping

    /// Server 1.51.0 (#218): the skip reason `excluded`, the `410`
    /// `measurement.excluded` of the single route, and a deleted reading that a
    /// `stats:` total no longer brings back.
    @Suite("1.51.0 measurements — excluded and deletions that stick", .serialized, .mockURLSession)
    struct MeasurementExcludedTests {
        static let owner = "account-s151"

        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.1",
            buildNumber: "344"
        )

        private static func makeAPI() -> APIClient {
            let keychain = InMemoryKeychain()
            try? keychain.setString("bearer-s151", forKey: KeychainKey.authToken)
            try? keychain.setString(owner, forKey: KeychainKey.userID)
            return APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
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

        private static func makeReplay(outbox: OutboxQueue) -> OutboxReplayService {
            let api = makeAPI()
            return OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                moodRepo: MoodRepository(api: api, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
                cycleRepo: CycleRepository(api: api, outbox: outbox),
                currentUserProvider: { Self.owner },
                attemptBackoff: 0
            )
        }

        /// A day total of steps, the `stats:` identity the statistics path posts.
        private static func dayTotal() -> HealthKitBatchEntryDTO {
            HealthKitBatchEntryDTO(
                hkIdentifier: HKQuantityTypeIdentifier.stepCount.rawValue,
                value: 8421,
                unit: "count",
                startDate: Date(timeIntervalSince1970: 1_796_000_000),
                endDate: Date(timeIntervalSince1970: 1_796_086_399),
                externalId: "stats:HKQuantityTypeIdentifierStepCount:2026-12-01"
            )
        }

        // MARK: - The skip reason

        @Test("excluded is spelled as the server sends it and is final")
        func excludedIsFinal() throws {
            #expect(MeasurementBatchAcceptance.Reason.excluded == "excluded")
            #expect(MeasurementBatchAcceptance.isDropped(skipReason: "excluded"))
            #expect(MeasurementBatchAcceptance.Policy.deployedMeasurementRoute.terminalSkipReasons.contains("excluded"))
            let response = HealthKitBatchResponseDTO(
                processed: 2,
                inserted: 1,
                duplicates: 0,
                skipped: [.init(index: 1, reason: "excluded")],
                entries: [.init(index: 0, status: .inserted), .init(index: 1, status: .skipped, reason: "excluded")]
            )
            try MeasurementBatchAcceptance.validate(postedCount: 2, response: response)
        }

        // MARK: - A deleted reading posted again as a day total

        @Test(
            "a stats: total answered deleted_in_healthlog or excluded leaves the outbox and is not sent again",
            arguments: ["deleted_in_healthlog", "excluded"]
        )
        func dayTotalIsNotRetried(reason: String) async throws {
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { Self.owner })
            try await outbox.enqueueHealthKitBatch(
                [Self.dayTotal()],
                encoder: .hlBatch,
                idempotencyKey: "s151-\(UUID().uuidString)",
                requiringCurrentOwner: Self.owner
            )
            let posts = OSAllocatedUnfairLock(initialState: 0)
            let answer = Self.respond(status: 200, #"""
            {"data":{"processed":1,"inserted":0,"duplicates":0,
            "skipped":[{"index":0,"reason":"\#(reason)"}],
            "entries":[{"index":0,"status":"skipped","reason":"\#(reason)"}]},"error":null}
            """#)
            MockURLProtocol.install { req in
                posts.withLock { $0 += 1 }
                return try answer(req)
            }
            let replay = Self.makeReplay(outbox: outbox)

            await HealthKitSkippedRowRegister.$bound.withValue(register) {
                await replay.runOnce()
            }
            #expect(await outbox.snapshot.isEmpty, "the day total is answered for good")
            #expect(await outbox.deadLetterCount == 0)
            #expect(await register.count(ownerID: Self.owner) == 0, "nobody's refusal, nothing to offer again")
            #expect(posts.withLock { $0 } == 1)

            await HealthKitSkippedRowRegister.$bound.withValue(register) {
                await replay.runOnce()
            }
            #expect(posts.withLock { $0 } == 1, "not retried")
        }

        // MARK: - The single route

        @Test("410 measurement.excluded is recognised by its code and by its reason")
        func singleRouteExcluded() async throws {
            let excluded = #"{"data":null,"error":"Gone","meta":{"errorCode":"measurement.excluded","reason":"excluded"}}"#
            let error = try #require(await Self.error(for: Self.respond(status: 410, excluded)))
            #expect(error.isExcludedFromSync)
            #expect(error.isFinalSyncRefusal)
            #expect(!error.isDeletedInHealthLog)
            #expect(error == .server(status: 410, code: "measurement.excluded", message: "Gone"))

            let reasonOnly = #"{"data":null,"error":"Gone","meta":{"errorCode":"some.code","reason":"excluded"}}"#
            #expect(try #require(await Self.error(for: Self.respond(status: 410, reasonOnly))).isFinalSyncRefusal)

            let otherGone = #"{"data":null,"error":"Gone","meta":{"errorCode":"glp1.doseChange.deleted"}}"#
            #expect(try #require(await Self.error(for: Self.respond(status: 410, otherGone))).isFinalSyncRefusal == false)
            #expect(!HLError.server(status: 409, code: "measurement.excluded", message: "").isFinalSyncRefusal)
        }
    }

    // swiftlint:enable force_unwrapping
#endif
