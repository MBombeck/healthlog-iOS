#if canImport(HealthKit) && canImport(SpeziHealthKit)
    import Foundation
    import HealthKit
    @testable import HealthLog
    import Synchronization
    import Testing

    // swiftlint:disable force_unwrapping

    // Server 1.49.0, contract part 1, 2.4 and 2.9: `computedAt` on `stats:`
    // rows, at most two bulk uploads on the wire, and a 429 that is a wait
    // rather than a failure. The verdict half (`deleted_in_healthlog`,
    // `stale`) is in `AppleHealthBulkContract149Tests.swift`.

    /// The uploader on a busy server.
    @Suite("1.49.0 bulk — a 429 is a wait, not a failure")
    struct MeasurementUploaderServerBusyTests {
        private typealias BatchServer = HealthSampleBackfillAndHoldTests.BatchServer
        static let now = Date(timeIntervalSince1970: 1_795_000_000)

        private static func entry(_ id: String) -> HealthKitBatchEntryDTO {
            SkipFixture.entry(id)
        }

        private static func uploader(_ error: HLError) -> MeasurementBatchUploader {
            MeasurementBatchUploader(
                api: BatchServer(failing: error),
                throttle: BatchSyncThrottle(maxPerWindow: 1000, jitter: 0 ... 0),
                clock: { now }
            )
        }

        @Test("the uploader pauses exactly as long as the server said and climbs no backoff step")
        func retryAfterSetsThePause() async {
            let uploader = Self.uploader(.rateLimited(retryAfter: 7))
            await #expect(throws: HLError.self) { _ = try await uploader.upload([Self.entry("a")]) }

            let snapshot = await uploader.backoffSnapshot()
            #expect(snapshot.failuresInWindow == 0)
            #expect(snapshot.step == 0)
            #expect(snapshot.blockedUntil == Self.now.addingTimeInterval(7))
            // Until then the wire is not touched; callers read this as "hold".
            await #expect(throws: BatchBackoffError.throttled(retryAfter: Self.now.addingTimeInterval(7))) {
                _ = try await uploader.upload([Self.entry("b")])
            }
        }

        @Test("a 429 without a wait pauses for the fallback")
        func missingRetryAfterUsesFallback() async {
            let uploader = Self.uploader(.rateLimited(retryAfter: nil))
            _ = try? await uploader.upload([Self.entry("a")])
            let snapshot = await uploader.backoffSnapshot()
            #expect(snapshot.failuresInWindow == 0)
            #expect(snapshot.blockedUntil == Self.now.addingTimeInterval(MeasurementBatchUploader.serverBusyFallbackWait))
        }

        @Test("any other failure still counts")
        func otherFailuresStillCount() async {
            let uploader = Self.uploader(.server(status: 500, code: nil, message: "boom"))
            for index in 0 ..< 6 {
                _ = try? await uploader.upload([Self.entry("e\(index)")])
            }
            let snapshot = await uploader.backoffSnapshot()
            #expect(snapshot.failuresInWindow == 6)
            #expect(snapshot.step == 1)
        }
    }

    /// `computedAt` on `stats:` rows.
    @Suite("1.49.0 bulk — computedAt on stats rows", .serialized)
    struct StatsComputedAtTests {
        private typealias Stats = HealthKitStatsDurabilityTests
        static let owner = "account-g-a-stats"
        static let computedAt = Date(timeIntervalSince1970: 1_791_554_000)

        private static func defaults(open: Bool) throws -> UserDefaults {
            let defaults = try #require(UserDefaults(suiteName: "g-a-stats-\(UUID().uuidString)"))
            if open {
                defaults.set(["measurement.stats-computed-at"], forKey: KnownServerVersion.capabilitiesDefaultsKey)
            }
            return defaults
        }

        private struct Harness {
            let coordinator: HealthKitStatisticsSyncCoordinator
            let api: VerdictBatchAPI
            let lease: HealthSyncAuthenticatedLease
            let registry: AuthenticatedSessionLeaseRegistry
        }

        private static func harness(
            open: Bool,
            _ verdict: @escaping @Sendable (HealthKitBatchEntryDTO) -> VerdictBatchAPI.Verdict = { _ in (.inserted, nil) }
        ) throws -> Harness {
            let defaults = try defaults(open: open)
            let registry = AuthenticatedSessionLeaseRegistry()
            registry.activate(ownerID: owner)
            let lease = try HealthSyncAuthenticatedLease.admit(
                from: registry,
                ownerID: owner,
                source: .dailyStatistics,
                bearerProvider: { "bearer-g-a" }
            )
            let api = VerdictBatchAPI(verdict)
            nonisolated(unsafe) let unsafeDefaults = defaults
            let coordinator = try HealthKitStatisticsSyncCoordinator(
                statisticsService: Stats.Reader(rows: []),
                cache: HealthKitDailyStatsCache(modelContainer: HealthKitDailyStatsCache.makeInMemory()),
                uploader: MeasurementBatchUploader(api: api, throttle: BatchSyncThrottle(maxPerWindow: 600, window: 60.0, jitter: 0 ... 0)),
                calendar: Stats.utc,
                clock: { Stats.now },
                admission: { lease },
                retry: OutboxQueue(inMemory: true, currentOwnerProvider: { owner }),
                defaultsProvider: { unsafeDefaults }
            )
            return Harness(coordinator: coordinator, api: api, lease: lease, registry: registry)
        }

        @Test("a day total carries the instant it was summed once the server takes the field")
        func dayTotalCarriesComputedAt() async throws {
            let harness = try Self.harness(open: true)
            let summary = await harness.coordinator.process(
                [Stats.row(1, value: 8000)],
                requiring: harness.lease,
                computedAt: Self.computedAt
            )
            #expect(summary.isComplete)
            let entry = try #require(harness.api.postedBatches.first?.first)
            #expect(entry.externalId.hasPrefix("stats:"))
            #expect(entry.computedAt == Self.computedAt)
        }

        @Test("a server that does not list the capability gets the row without the key")
        func olderServerGetsNoKey() async throws {
            let harness = try Self.harness(open: false)
            _ = await harness.coordinator.process([Stats.row(1, value: 8000)], requiring: harness.lease, computedAt: Self.computedAt)
            let entry = try #require(harness.api.postedBatches.first?.first)
            #expect(entry.computedAt == nil)
            let body = try JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: [entry]))
            #expect(String(data: body, encoding: .utf8)?.contains("computedAt") == false)
        }

        @Test("the gate is the server's own key; the reading-timezone key alone opens nothing")
        func ownCapabilityKey() throws {
            #expect(HealthKitStatsComputedAt.capability == "measurement.stats-computed-at")
            let defaults = try Self.defaults(open: false)
            let stat = Stats.entry("stats:\(Stats.steps):2026-10-08")

            // A 1.49.0 server before the key: it lists the other 1.49.0 keys.
            defaults.set(["measurement.reading-timezone"], forKey: KnownServerVersion.capabilitiesDefaultsKey)
            #expect(!HealthKitStatsComputedAt.isSent(defaults: defaults))
            #expect(HealthKitStatsComputedAt.stamp(stat, computedAt: Self.computedAt, defaults: defaults).computedAt == nil)

            defaults.set(
                ["measurement.reading-timezone", "measurement.stats-computed-at"],
                forKey: KnownServerVersion.capabilitiesDefaultsKey
            )
            #expect(HealthKitStatsComputedAt.isSent(defaults: defaults))
            #expect(HealthKitStatsComputedAt.stamp(stat, computedAt: Self.computedAt, defaults: defaults).computedAt == Self.computedAt)
        }

        @Test("only a stats row is stamped, and the stamp is taken off for a server that does not take it")
        func stampRule() throws {
            let open = try Self.defaults(open: true)
            let closed = try Self.defaults(open: false)
            let sample = SkipFixture.entry("8AD2A9CB-3F0C-4E4D-9C1E-4B7E2A1D6F30")
            let stat = Stats.entry("stats:\(Stats.steps):2026-10-08")

            #expect(HealthKitStatsComputedAt.stamp(sample, computedAt: Self.computedAt, defaults: open).computedAt == nil)
            let stamped = HealthKitStatsComputedAt.stamp(stat, computedAt: Self.computedAt, defaults: open)
            #expect(stamped.computedAt == Self.computedAt)
            #expect(HealthKitStatsComputedAt.gated(stamped, defaults: open).computedAt == Self.computedAt)
            #expect(HealthKitStatsComputedAt.gated(stamped, defaults: closed).computedAt == nil)
            #expect(HealthKitStatsComputedAt.stamp(stat, computedAt: Self.computedAt, defaults: closed) == stat)
        }

        @Test("the wire form is an ISO instant, and a page stored before the field decodes without it")
        func wireForm() throws {
            let stamped = Stats.entry("stats:\(Stats.steps):2026-10-08").withComputedAt(Self.computedAt)
            let body = try JSONEncoder.hlBatch.encode(stamped)
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(object["computedAt"] as? String == "2026-10-09T13:53:20Z")
            #expect(stamped.withTimeZone("Europe/Berlin").computedAt == Self.computedAt)
            #expect(stamped.withServerWireName().computedAt == Self.computedAt)

            let old = #"{"hkIdentifier":"HKQuantityTypeIdentifierStepCount","value":1,"unit":"steps","#
                + #""startDate":"2026-10-08T00:00:00Z","endDate":"2026-10-08T00:00:00Z","externalId":"stats:x:2026-10-08"}"#
            let decoded = try BatchUploadOutcomeTests.batchDecoder().decode(HealthKitBatchEntryDTO.self, from: Data(old.utf8))
            #expect(decoded.computedAt == nil)
        }

        @Test("a day the server answers stale is done: the sweep is complete and the day is not sent again")
        func staleDayIsNotSentAgain() async throws {
            let harness = try Self.harness(open: true) { _ in (.skipped, "stale") }

            let first = await harness.coordinator.process(
                [Stats.row(1, value: 8000)],
                requiring: harness.lease,
                computedAt: Self.computedAt
            )
            #expect(first.isComplete, "the other device's newer total stays, nothing failed")
            #expect(harness.api.postedBatches.count == 1)

            let second = await harness.coordinator.process([Stats.row(1, value: 8000)], requiring: harness.lease)
            #expect(second.isComplete)
            #expect(harness.api.postedBatches.count == 1, "the unchanged day does not go out again")

            // A changed total is this device's news and goes out.
            _ = await harness.coordinator.process([Stats.row(1, value: 8100)], requiring: harness.lease)
            #expect(harness.api.postedBatches.count == 2)
        }
    }

    /// The two places for bulk uploads.
    @Suite("1.49.0 bulk — at most two uploads on the wire", .serialized, .mockURLSession)
    struct BulkUploadGateTests {
        @Test("the gate covers exactly the nine bulk routes, POST only")
        func coverage() {
            let routes = [
                "/api/measurements/batch", "/api/insights/ecg", "/api/workouts/batch", "/api/symptoms/events/batch",
                "/api/nutrients/batch", "/api/mood-entries/bulk", "/api/cycle/day-logs/bulk",
                "/api/medications/intake/bulk", "/api/labs/fhir-batch"
            ]
            #expect(BulkUploadGate.paths == Set(routes))
            for route in routes {
                #expect(BulkUploadGate.covers(method: .post, path: route))
                #expect(!BulkUploadGate.covers(method: .get, path: route))
            }
            #expect(!BulkUploadGate.covers(method: .post, path: "/api/mood-entries"))
            #expect(!BulkUploadGate.covers(method: .post, path: "/api/medications/med-1/intake"))
            #expect(!BulkUploadGate.covers(method: .delete, path: "/api/measurements/by-external-ids"))
        }

        @Test("never more than two hold a place, and every waiter gets one")
        func neverMoreThanTwo() async {
            let gate = BulkUploadGate(limit: 2)
            let running = Mutex((now: 0, peak: 0, done: 0))
            await withTaskGroup(of: Void.self) { group in
                for _ in 0 ..< 12 {
                    group.addTask {
                        try? await gate.acquire()
                        running.withLock {
                            $0.now += 1
                            $0.peak = max($0.peak, $0.now)
                        }
                        try? await Task.sleep(for: .milliseconds(15))
                        running.withLock {
                            $0.now -= 1
                            $0.done += 1
                        }
                        gate.release()
                    }
                }
            }
            let result = running.withLock { $0 }
            #expect(result.peak == 2)
            #expect(result.done == 12)
            #expect(gate.waitingCount == 0)
        }

        @Test("a cancelled waiter leaves the line and takes no place with it")
        func cancelledWaiterLeaves() async throws {
            let gate = BulkUploadGate(limit: 2)
            try await gate.acquire()
            try await gate.acquire()
            let waiter = Task { try await gate.acquire() }
            try await Self.eventually { gate.waitingCount == 1 }

            waiter.cancel()
            await #expect(throws: CancellationError.self) { try await waiter.value }
            #expect(gate.waitingCount == 0)

            // Both places come back, and only those two.
            gate.release()
            gate.release()
            try await gate.acquire()
            try await gate.acquire()
            let third = Task { try await gate.acquire() }
            try await Self.eventually { gate.waitingCount == 1 }
            gate.release()
            try await third.value
        }

        @Test("the client holds a third bulk upload back until a place is free; other requests pass")
        func clientGatesBulkRoutesOnly() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-g-a", forKey: KeychainKey.authToken)
            try keychain.setString("account-g-a-gate", forKey: KeychainKey.userID)
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local"),
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "322"
            )
            let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
            let seen = Mutex<[String]>([])
            MockURLProtocol.install { req in
                let path = req.url?.path ?? ""
                seen.withLock { $0.append(path) }
                let json = path == "/api/cycle/day-logs/bulk"
                    ? #"{"data":{"entries":[{"index":0,"status":"inserted"}]},"error":null}"#
                    : #"{"data":{"entries":[]},"error":null}"#
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!, Data(json.utf8))
            }
            let repo = try CycleRepository(api: api, outbox: OutboxQueue(inMemory: true))
            let write = CycleDayLogWrite(date: "2026-11-10", flow: .medium, loggedAt: "2026-11-10T08:00:00Z")

            // Two uploads are on the wire.
            try await api.bulkGate.acquire()
            try await api.bulkGate.acquire()
            let third = Task { try await repo.bulk([write]) }
            try await Self.eventually { api.bulkGate.waitingCount == 1 }
            #expect(seen.withLock { $0 }.isEmpty, "the third upload has not left the device")

            // A request that is no bulk upload is not held.
            let other: APIRequest<CycleBulkResponse> = .get("/api/cycle/unrelated")
            _ = try await api.send(other)
            #expect(seen.withLock { $0 } == ["/api/cycle/unrelated"])

            api.bulkGate.release()
            let response = try await third.value
            #expect(response.entries.count == 1)
            #expect(seen.withLock { $0 }.last == "/api/cycle/day-logs/bulk")

            // The finished upload gave its place back.
            api.bulkGate.release()
            try await api.bulkGate.acquire()
            try await api.bulkGate.acquire()
            #expect(api.bulkGate.waitingCount == 0)
        }

        private static func eventually(_ condition: @Sendable () -> Bool) async throws {
            for _ in 0 ..< 400 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("condition not reached in time")
        }
    }

    // swiftlint:enable force_unwrapping
#endif
