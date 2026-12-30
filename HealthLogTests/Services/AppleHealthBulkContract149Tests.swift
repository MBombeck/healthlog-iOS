#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    // swiftlint:disable force_unwrapping

    // Server 1.49.0, contract part 1, 2.3, 2.4 and 2.9: what the Apple Health
    // bulk routes answer for a row the person deleted in HealthLog, for an
    // older day total, and when the server is busy.
    //
    // Up to build 321 `skipped` + `deleted_in_healthlog` was on no allowlist.
    // One such measurement held its whole page, parked it in the outbox for
    // good and counted against the uploader's backoff; a cycle day stayed in
    // the outbox for ever; an Apple Health dose went out again with every
    // sweep. The update path is the case that matters: an installation that
    // already holds such a page or row must get rid of it.

    /// The two new reasons in the measurement gate.
    @Suite("1.49.0 bulk — deleted_in_healthlog and stale are final")
    struct BulkDroppedSkipAcceptanceTests {
        @Test("the server's words are spelled exactly")
        func spelling() {
            #expect(MeasurementBatchAcceptance.Reason.deletedInHealthLog == "deleted_in_healthlog")
            #expect(MeasurementBatchAcceptance.Reason.stale == "stale")
            // Server 1.51.0 adds `excluded` (#218) and `lower_than_stored`.
            #expect(MeasurementBatchAcceptance.droppedSkipReasons == [
                "deleted_in_healthlog", "stale", "excluded", "lower_than_stored"
            ])
            #expect(CycleRepository.deletedInHealthLogReason == "deleted_in_healthlog")
            #expect(AppleHealthMedicationImporter.deletedInHealthLogReason == "deleted_in_healthlog")
        }

        @Test(
            "a page with a deleted row and an older day total is completely accepted",
            arguments: ["deleted_in_healthlog", "stale", "excluded"]
        )
        func terminal(reason: String) throws {
            let response = HealthKitBatchResponseDTO(
                processed: 2,
                inserted: 1,
                duplicates: 0,
                skipped: [.init(index: 1, reason: reason)],
                entries: [.init(index: 0, status: .inserted), .init(index: 1, status: .skipped, reason: reason)]
            )
            try MeasurementBatchAcceptance.validate(postedCount: 2, response: response)
            // The older shape: the skip only in `skipped[]`.
            let onlySkippedArray = HealthKitBatchResponseDTO(
                processed: 2,
                inserted: 1,
                duplicates: 0,
                skipped: [.init(index: 1, reason: reason)],
                entries: [.init(index: 0, status: .inserted)]
            )
            try MeasurementBatchAcceptance.validate(postedCount: 2, response: onlySkippedArray)
        }

        @Test("a reason nobody named still holds, and so does a skip without one")
        func unknownStillHolds() {
            for reason in ["zz_from_the_future", nil] as [String?] {
                let response = HealthKitBatchResponseDTO(
                    processed: 1,
                    inserted: 0,
                    duplicates: 0,
                    skipped: [],
                    entries: [.init(index: 0, status: .skipped, reason: reason)]
                )
                #expect(throws: MeasurementBatchAcceptanceError.self) {
                    try MeasurementBatchAcceptance.validate(postedCount: 1, response: response)
                }
                #expect(!MeasurementBatchAcceptance.isDropped(skipReason: reason))
            }
        }
    }

    /// The live page: nothing held, nothing parked, nothing registered, no
    /// step towards the backoff.
    @Suite("1.49.0 bulk — a deleted measurement on a live page")
    struct BulkDroppedSkipConsumptionTests {
        private typealias RecordingRetry = HealthSampleBackfillAndHoldTests.RecordingRetry

        @Test(
            "the page commits, the outbox stays empty, the register stays empty, the uploader counts no failure",
            arguments: ["deleted_in_healthlog", "stale", "excluded"]
        )
        func droppedRowDoesNotHoldThePage(reason: String) async throws {
            let registry = AuthenticatedSessionLeaseRegistry()
            let lease = try CollectorFixture.makeLease(registry: registry)
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            let retry = RecordingRetry()
            let api = VerdictBatchAPI { entry in entry.value == 0.96 ? (.skipped, reason) : (.inserted, nil) }
            let uploader = MeasurementBatchUploader(api: api, throttle: BatchSyncThrottle(maxPerWindow: 1000, jitter: 0 ... 0))
            let gate = HealthSampleWireGate(dailyStatsEnabled: false, hrBucketGate: nil)
            let consumption = HealthSampleConsumption(
                uploader: uploader,
                gate: gate,
                retry: retry,
                skipRegister: register,
                build: "322"
            )

            let (outcome, tally) = await consumption.transmitReporting(
                gate.map([0.95, 0.96, 0.97].map(SkipFixture.spo2Sample)),
                admitted: lease
            )

            #expect(HealthSyncCursorPolicy.required.decide(outcome) == .commit)
            #expect(!outcome.durableRetryPersisted)
            #expect(await retry.rows.isEmpty, "nothing is parked")
            #expect(await register.count(ownerID: lease.ownerID) == 0, "a dropped row is not a refusal")
            #expect(tally == HealthSampleServerTally(accepted: 2, skipped: 0, parked: 0))
            let backoff = await uploader.backoffSnapshot()
            #expect(backoff.failuresInWindow == 0)
            #expect(backoff.blockedUntil == nil)
            #expect(api.postedBatches.count == 1, "one post, no second attempt")
        }
    }

    /// The update path of the outbox and of the skip register.
    @Suite("1.49.0 bulk — an existing installation lets go", .serialized, .mockURLSession)
    struct BulkDroppedSkipUpdatePathTests {
        static let owner = "account-g-a"

        private static let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "322"
        )

        private func makeAPI() -> APIClient {
            let keychain = InMemoryKeychain()
            try? keychain.setString("bearer-g-a", forKey: KeychainKey.authToken)
            try? keychain.setString(Self.owner, forKey: KeychainKey.userID)
            return APIClient(environment: Self.env, keychain: keychain, sessionConfiguration: .mock())
        }

        private func respond(_ json: String) {
            MockURLProtocol.install { req in
                let response = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data(json.utf8))
            }
        }

        private func makeReplay(outbox: OutboxQueue) -> OutboxReplayService {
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

        private static func reading(_ identity: String) -> HealthKitBatchEntryDTO {
            HealthKitBatchEntryDTO(
                hkIdentifier: HKQuantityTypeIdentifier.bodyMass.rawValue,
                value: 81.5,
                unit: "kg",
                startDate: Date(timeIntervalSince1970: 1_790_000_000),
                endDate: Date(timeIntervalSince1970: 1_790_000_000),
                externalId: identity
            )
        }

        @Test("a page build 321 parked because of a deleted row drains with its next replay, unregistered")
        func parkedMeasurementPageDrains() async throws {
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { Self.owner })
            // What build 321 left behind: the whole page, parked.
            try await outbox.enqueueHealthKitBatch(
                [Self.reading("mass-deleted"), Self.reading("mass-kept")],
                encoder: .hlBatch,
                idempotencyKey: "g-a-\(UUID().uuidString)",
                requiringCurrentOwner: Self.owner
            )
            respond(#"""
            {"data":{"processed":2,"inserted":0,"duplicates":1,
            "skipped":[{"index":0,"reason":"deleted_in_healthlog"}],
            "entries":[{"index":0,"status":"skipped","reason":"deleted_in_healthlog"},{"index":1,"status":"duplicate"}]},"error":null}
            """#)

            await HealthKitSkippedRowRegister.$bound.withValue(register) {
                await makeReplay(outbox: outbox).runOnce()
            }

            #expect(await outbox.snapshot.isEmpty, "the page is answered for good")
            #expect(await outbox.deadLetterCount == 0)
            #expect(await register.count(ownerID: Self.owner) == 0, "deleted in HealthLog is nobody's refusal")
        }

        @Test("a cycle day build 321 kept in the outbox drains; a failed write still waits")
        func stuckCycleDayDrains() async throws {
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { nil })
            let write = CycleDayLogWrite(
                date: "2026-11-02",
                flow: .medium,
                loggedAt: "2026-11-02T08:00:00Z",
                source: "APPLE_HEALTH",
                externalId: "cycle-hk:2026-11-02"
            )
            let payload = try JSONEncoder.hlDefault.encode(OutboxQueue.Payloads.LogCycleDayLog(write: write))
            try await outbox.enqueue(.init(kind: .logCycleDayLog, payload: payload, idempotencyKey: "g-a-cycle"))
            let api = makeAPI()
            let replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                moodRepo: MoodRepository(api: api, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
                cycleRepo: CycleRepository(api: api, outbox: outbox),
                currentUserProvider: { nil },
                attemptBackoff: 0
            )

            respond(Self.skippedDay("upsert_failed"))
            await replay.runOnce()
            #expect(await outbox.snapshot.count == 1, "a failed write is sent again")

            respond(Self.skippedDay("zz_from_the_future"))
            await replay.runOnce()
            #expect(await outbox.snapshot.count == 1, "an unknown reason is not final")

            respond(Self.skippedDay("deleted_in_healthlog"))
            await replay.runOnce()
            #expect(await outbox.snapshot.isEmpty, "the day was deleted in HealthLog: the row goes")
            #expect(await outbox.deadLetterCount == 0)
        }

        private static func skippedDay(_ reason: String) -> String {
            #"{"data":{"entries":[{"index":0,"status":"skipped","id":"day-1","externalId":"cycle-hk:2026-11-02","reason":"\#(reason)"}]}}"#
        }

        @Test("a register file with a deleted symptom from build 321 loses that row on load")
        func registeredDeletedRowLeavesOnLoad() async throws {
            let backing = SkipRegisterBacking()
            let old = HealthKitSkippedRowRegister(storage: backing.storage)
            try await old.record(
                [
                    HealthKitSkippedEntry(entry: Self.reading("gone"), reason: "value_out_of_range"),
                    HealthKitSkippedEntry(entry: Self.reading("stays"), reason: "unstable_external_id")
                ],
                ownerID: Self.owner,
                build: "321"
            )
            // Rewrite the file the way build 321 wrote it for a deleted row.
            let stored = try #require(try backing.storage.load())
            let text = try #require(String(data: stored, encoding: .utf8))
            #expect(text.contains("value_out_of_range"))
            try backing.storage.save(Data(text.replacingOccurrences(of: "value_out_of_range", with: "deleted_in_healthlog").utf8))

            let updated = HealthKitSkippedRowRegister(storage: backing.storage)
            #expect(await updated.rows(ownerID: Self.owner).map(\.id) == ["stays"])

            // And nobody can put one in again.
            try await updated.record(
                [HealthKitSkippedEntry(entry: Self.reading("again"), reason: "deleted_in_healthlog")],
                ownerID: Self.owner,
                build: "322"
            )
            #expect(await updated.rows(ownerID: Self.owner).map(\.id) == ["stays"])
            #expect(await HealthKitSkippedRowRegister(storage: backing.storage).count(ownerID: Self.owner) == 1)
        }

        @Test("a registered row the server now answers as deleted leaves the register on the re-offer")
        func reofferDropsDeletedRow() async throws {
            let register = HealthKitSkippedRowRegister(storage: SkipRegisterBacking().storage)
            try await register.record(
                [
                    HealthKitSkippedEntry(entry: SkipFixture.entry("uuid-1"), reason: "value_out_of_range"),
                    HealthKitSkippedEntry(entry: SkipFixture.entry("uuid-2", value: 0.5), reason: "value_out_of_range")
                ],
                ownerID: Self.owner,
                build: "321"
            )
            let api = VerdictBatchAPI { entry in
                entry.externalId == "uuid-1" ? (.skipped, "deleted_in_healthlog") : SkipFixture.outOfRange
            }
            let uploader = MeasurementBatchUploader(api: api, throttle: BatchSyncThrottle())
            let offer = HealthKitSkippedRowReoffer(register: register) { try await uploader.upload($0) }

            let summary = await offer.run(ownerID: Self.owner, build: "322", force: false)

            #expect(summary == .init(offered: 2, stored: 0, stillRefused: 1, transportFailed: false))
            #expect(await register.rows(ownerID: Self.owner).map(\.id) == ["uuid-2"])
            #expect(await offer.run(ownerID: Self.owner, build: "322", force: false) == .nothingToOffer)
        }
    }

    /// Cycle days on the live sweep.
    @Suite("1.49.0 bulk — cycle day verdicts", .serialized, .mockURLSession)
    struct CycleBulkFinalSkipTests {
        static let owner = "account-g-a-cycle"

        /// One answered row per element, in index order; `nil` is a skip
        /// without a reason, `"inserted"` a stored row.
        private static func response(_ verdicts: [String?]) throws -> CycleBulkResponse {
            let entries = verdicts.enumerated().map { index, verdict in
                switch verdict {
                case "inserted"?: #"{"index":\#(index),"status":"inserted"}"#
                case let reason?: #"{"index":\#(index),"status":"skipped","reason":"\#(reason)"}"#
                case nil: #"{"index":\#(index),"status":"skipped"}"#
                }
            }.joined(separator: ",")
            return try JSONDecoder().decode(CycleBulkResponse.self, from: Data(#"{"entries":[\#(entries)]}"#.utf8))
        }

        @Test("a final skip is terminal; a failed write, an unknown reason and a bare skip hold")
        func finalSkipsAreTerminal() throws {
            let verdict = try CycleHealthKitImporter.acceptance(
                of: Self.response([
                    "deleted_in_healthlog", "unstable_external_id", "upsert_failed", "constraint",
                    "zz_from_the_future", nil, "inserted"
                ]),
                sliceCount: 7
            )
            #expect(verdict == [
                .terminalAccepted, .terminalAccepted, .nonterminal, .nonterminal, .nonterminal, .nonterminal,
                .terminalAccepted
            ])
            #expect(CycleRepository.finalSkipReasons == ["unstable_external_id", "deleted_in_healthlog"])
        }

        private static func write(_ date: String) -> CycleDayLogWrite {
            CycleDayLogWrite(
                date: date,
                flow: .medium,
                loggedAt: "\(date)T08:00:00Z",
                source: "APPLE_HEALTH",
                externalId: "cycle-hk:\(date)"
            )
        }

        private static func makeImporter(outbox: OutboxQueue) throws -> CycleHealthKitImporter {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-g-a", forKey: KeychainKey.authToken)
            try keychain.setString(owner, forKey: KeychainKey.userID)
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "322"
            )
            let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
            return try CycleHealthKitImporter(
                store: HKHealthStore(),
                repo: CycleRepository(api: api, outbox: outbox),
                userID: owner,
                defaults: #require(UserDefaults(suiteName: "g-a-cycle-\(UUID().uuidString)"))
            )
        }

        private static func lease() throws -> (HealthSyncAuthenticatedLease, AuthenticatedSessionLeaseRegistry) {
            let registry = AuthenticatedSessionLeaseRegistry()
            registry.activate(ownerID: owner)
            let lease = try HealthSyncAuthenticatedLease.admit(
                from: registry,
                ownerID: owner,
                source: .cycle,
                bearerProvider: { "bearer-g-a" }
            )
            return (lease, registry)
        }

        @Test("the sweep passes a day deleted in HealthLog without queueing it")
        func deletedDayIsNotQueued() async throws {
            let (lease, registry) = try Self.lease()
            MockURLProtocol.install { req in
                let json = #"""
                {"data":{"entries":[{"index":0,"status":"skipped","id":"d0","externalId":"cycle-hk:2026-11-10","reason":"deleted_in_healthlog"},
                {"index":1,"status":"updated"}]},"error":null}
                """#
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(json.utf8))
            }
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { Self.owner })
            let importer = try Self.makeImporter(outbox: outbox)

            let page = await importer.drain([Self.write("2026-11-10"), Self.write("2026-11-11")], requiring: lease)

            #expect(HealthSyncCursorPolicy.installed.decide(page) == .commit)
            #expect(!page.durableRetryPersisted)
            #expect(await outbox.snapshot.isEmpty, "nothing to send again")
            _ = registry
        }

        @Test("a 429 holds the anchor and queues nothing")
        func busyServerHoldsWithoutQueue() async throws {
            let (lease, registry) = try Self.lease()
            let posts = Mutex(0)
            MockURLProtocol.install { req in
                posts.withLock { $0 += 1 }
                // Beyond what the transport waits out itself.
                let headers = ["Retry-After": "120", "X-RateLimit-Limit": "2", "X-RateLimit-Remaining": "0"]
                let json = #"{"data":null,"error":"The server is busy with other uploads; try again shortly","meta":{"errorCode":"http.rate_limited"}}"#
                return (HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: "HTTP/1.1", headerFields: headers)!, Data(json.utf8))
            }
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { Self.owner })
            let importer = try Self.makeImporter(outbox: outbox)

            let page = await importer.drain([Self.write("2026-11-10")], requiring: lease)

            #expect(HealthSyncCursorPolicy.installed.decide(page) != .commit, "the window is read again")
            #expect(!page.durableRetryPersisted)
            #expect(await outbox.snapshot.isEmpty, "a busy server is not a reason to park")
            #expect(posts.withLock { $0 } == 1)
            _ = registry
        }
    }

    /// Apple Health doses.
    @Suite("1.49.0 bulk — a dose deleted in HealthLog is settled", .serialized, .mockURLSession)
    struct AppleHealthDoseDeletedInHealthLogTests {
        @Test("the dose is settled by the first answer and never posted again")
        func deletedDoseIsSettled() async throws {
            let (api, kc) = MedFixtures.makeAPI()
            let bulkPosts = Mutex(0)
            MockURLProtocol.install { req in
                let path = req.url?.path ?? ""
                if path == "/api/medications", req.httpMethod == "GET" {
                    let rows = [(id: "srv-existing", name: "Med", externalId: Optional(MedFixtures.conceptA))]
                    return (MedFixtures.ok(req), Data(MedFixtures.medListEnvelope(rows).utf8))
                }
                if path == "/api/medications/intake/bulk" {
                    bulkPosts.withLock { $0 += 1 }
                    // 1.49.0: no `id`, `slotInstant: null`, counted in `skipped`.
                    let json = #"""
                    {"data":{"processed":2,"inserted":1,"updated":0,"duplicates":0,
                    "skipped":[{"index":1,"reason":"deleted_in_healthlog"}],
                    "entries":[{"index":0,"status":"inserted","id":"intake-1","slotInstant":null},
                    {"index":1,"status":"skipped","reason":"deleted_in_healthlog","slotInstant":null}]},"error":null}
                    """#
                    return (MedFixtures.ok(req), Data(json.utf8))
                }
                return (MedFixtures.ok(req), Data(MedFixtures.emptyBulk.utf8))
            }
            let doses = [
                AppleHealthDoseRecord(
                    eventUUID: "8AD2A9CB-3F0C-4E4D-9C1E-4B7E2A1D6F30",
                    conceptIdentifier: MedFixtures.conceptA,
                    logStatus: .taken,
                    scheduledAt: Date(timeIntervalSince1970: 1_783_000_000),
                    takenAt: Date(timeIntervalSince1970: 1_783_000_300)
                ),
                AppleHealthDoseRecord(
                    eventUUID: "3F0C4E4D-9C1E-4B7E-2A1D-6F30AD2A9CB1",
                    conceptIdentifier: MedFixtures.conceptA,
                    logStatus: .taken,
                    scheduledAt: Date(timeIntervalSince1970: 1_783_000_600),
                    takenAt: Date(timeIntervalSince1970: 1_783_000_900)
                )
            ]
            let reader = FakeMedicationReader(
                medications: [AppleHealthMedicationRecord(conceptIdentifier: MedFixtures.conceptA, name: "Med")],
                doses: doses
            )
            let fixture = try MedFixtures.makeImporter(api: api, keychain: kc, reader: reader)

            let first = await fixture.importer.sync()
            #expect(first.dosesInserted == 1)
            #expect(first.dosesSkipped == 1)
            #expect(first.failedBatches == 0)
            #expect(fixture.ledger.pendingIdentities().isEmpty, "the deleted dose is done, not owed")
            #expect(bulkPosts.withLock { $0 } == 1)

            // The trailing re-read sees both doses again.
            _ = await fixture.importer.sync()
            #expect(bulkPosts.withLock { $0 } == 1, "nothing is sent a second time")
        }

        @Test("a failed write and an unknown medication are not settled")
        func otherSkipsStayOwed() {
            let final = AppleHealthMedicationImporter.finalSkipReasons
            #expect(final == ["unstable_external_id", "intake_not_tracked", "deleted_in_healthlog", "unwritable"])
            #expect(!final.contains("medication_not_found"))
        }
    }

    // swiftlint:enable force_unwrapping
#endif
