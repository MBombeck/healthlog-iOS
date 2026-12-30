import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The Apple Health routes against the server's contract (#295, #296,
/// #300, #301, #372): the examples of its note, and the ways out it names.
@Suite("Apple Health, contract 1.51", .serialized, .mockURLSession)
struct AppleHealthContractTests {
    private static func instant(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text) ?? .distantPast
    }

    // MARK: - Measurements

    private static func sent(_ entry: HealthKitBatchEntryDTO) throws -> String {
        try Contract151.sent(JSONEncoder.hlBatch.encode(HealthKitBatchPayload(entries: [entry], syncTrigger: .background)))
    }

    @Test("a reading names its app, its device and how it was recorded, byte for byte")
    func origin() throws {
        let at = Self.instant("2026-12-24T06:31:00Z")
        var entry = HealthKitBatchEntryDTO(
            hkIdentifier: "HKQuantityTypeIdentifierBodyMass", value: 74.2, unit: "kg", startDate: at, endDate: at,
            externalId: "5B0E2C2A-0000-4000-8000-000000000001", externalSourceVersion: "iPhone17,1", deviceType: .scale
        )
        entry.sourceBundleId = "com.withings.wiScaleNG"
        entry.deviceManufacturer = "Withings"
        entry.deviceModel = "Body+"
        entry.recordingMethod = .automatic
        #expect(try Self.sent(entry) == Contract151.request("measurements-batch-origin"))
    }

    @Test("a glucose reading says that it was taken after a meal, byte for byte")
    func mealTime() throws {
        let at = Self.instant("2026-12-24T12:40:00Z")
        var entry = HealthKitBatchEntryDTO(
            hkIdentifier: "HKQuantityTypeIdentifierBloodGlucose", value: 132, unit: "mg/dL", startDate: at, endDate: at,
            externalId: "5B0E2C2A-0000-4000-8000-000000000002"
        )
        entry.glucoseMealTime = .postprandial
        #expect(try Self.sent(entry) == Contract151.request("measurements-batch-meal"))
    }

    @Test("a reading the direct connection brought is settled like any other duplicate", arguments: [
        "measurements-batch-origin", "ahbatch/measurements-batch-direct"
    ])
    func settled(name: String) throws {
        let answer: HealthKitBatchResponseDTO = try Contract151.answer(name)
        #expect(throws: Never.self) {
            try MeasurementBatchAcceptance.validate(postedCount: 1, response: answer, policy: .deployedMeasurementRoute)
        }
        if name.hasSuffix("direct") {
            #expect(answer.entries.first?.reason == MeasurementBatchAcceptance.Reason.sameReadingOtherSource)
        }
    }

    @Test("a batch reads as the server's own example, every field under its name")
    func batch() throws {
        let example = try JSONDecoder.hlDefault.decode(
            HealthKitBatchPayload.self, from: Contract151.body("ahbatch/measurements-batch.request.json")
        )
        #expect(example.entries.map(\.sourceBundleId) == ["com.withings.wiScaleNG", "com.lifescan.reveal", nil])
        #expect(example.entries.map(\.recordingMethod) == [.automatic, .manual, nil])
        #expect(example.entries.map(\.glucoseMealTime) == [nil, .postprandial, .preprandial])
        let suite = "origin-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        func listed(_ keys: [String]) throws -> [HealthKitBatchEntryDTO] {
            KnownServerVersion.record(ServerVersionInfo(version: "1.51.0", features: keys), defaults: defaults)
            return example.entries.map { HealthKitSampleDetails.listed($0, defaults: defaults) }
        }
        #expect(try listed(["apple-health.record-origin", "apple-health.glucose-meal-time"]) == example.entries)
        let bare = try listed([])
        #expect(bare.allSatisfy { $0.sourceBundleId == nil && $0.deviceModel == nil && $0.recordingMethod == nil })
        #expect(bare.allSatisfy { $0.deviceManufacturer == nil && $0.glucoseMealTime == nil })
        #expect(bare.map(\.externalSourceVersion) == example.entries.map(\.externalSourceVersion), "this one always went out")
    }

    /// The person deleted the direct reading; the copy from Apple Health was
    /// never sent before.
    @Test("a first send answered with deleted in HealthLog is final and leaves nothing behind")
    func deletedBeforeFirstSend() throws {
        let json = #"{"processed":2,"inserted":1,"updated":0,"duplicates":0,"failed":0,"skipped":[{"index":1,"reason":"deleted_in_healthlog"}],"#
            + #""entries":[{"index":0,"status":"inserted"},{"index":1,"status":"skipped","reason":"deleted_in_healthlog"}]}"#
        let answer = try JSONDecoder.hlDefault.decode(HealthKitBatchResponseDTO.self, from: Data(json.utf8))
        #expect(throws: Never.self) {
            try MeasurementBatchAcceptance.validate(postedCount: 2, response: answer, policy: .deployedMeasurementRoute)
        }
        #expect(MeasurementBatchAcceptance.isDropped(skipReason: "deleted_in_healthlog"))
    }

    @Test("an unreadable encoding goes out plain, a body too large does not")
    func encodings() throws {
        func code(_ name: String, _ status: Int) throws -> String? {
            guard case let .server(_, code, _) = try Contract151.refusal(name, status: status) else { return nil }
            return code
        }
        #expect(try BatchBodyGzip.refusesEncoding(status: 400, errorCode: code("ahbatch/measurements-batch-refused-400", 400)))
        #expect(try BatchBodyGzip.refusesEncoding(status: 415, errorCode: code("ahbatch/measurements-batch-refused-415", 415)))
        #expect(try !BatchBodyGzip.refusesEncoding(status: 413, errorCode: code("ahbatch/measurements-batch-refused-413", 413)))
        #expect(try MeasurementBatchUploader.asksForLess(
            Contract151.refusal("ahbatch/measurements-batch-refused-413", status: 413),
            than: 2
        ))
    }

    // MARK: - Direct connections

    @Test("two stretches of one app are both left out, and the days between them are not")
    func stretches() throws {
        let config: HealthKitSyncConfig = try Contract151.answer("integrations-healthkit-skip-bundles")
        let list = try #require(config.directSources)
        #expect(list.sources.count == 3)
        #expect(!list.isUnsupported)
        let sleep = HealthKitDirectSource.windows(for: "HKCategoryTypeIdentifierSleepAnalysis", in: list.sources)
        #expect(sleep["com.ouraring.oura"]?.count == 2)
        var state = HealthKitDirectSourceState()
        state.apply(sleep, at: Self.instant("2026-12-24T10:00:00Z"))
        #expect(state.leavesOut(app: "com.ouraring.oura", end: Self.instant("2026-11-30T05:47:00Z")))
        #expect(!state.leavesOut(app: "com.ouraring.oura", end: Self.instant("2026-12-04T06:00:00Z")))
        #expect(state.leavesOut(app: "com.ouraring.oura", end: Self.instant("2026-12-20T06:00:00Z")))
    }

    /// After a pause of more than two weeks one answer ends the known stretch
    /// and names the next one.
    @Test("an end and a new stretch in one answer owe only the pause between them")
    func pause() throws {
        let app = "com.ouraring.oura"
        let sleep = "HKCategoryTypeIdentifierSleepAnalysis"
        let known: HealthKitSyncConfig = try Contract151.answer("ahbatch/integrations-healthkit")
        let ended = try #require(known.directSources?.sources.first { $0.bundleID == app })
        let until = try #require(ended.until)
        var state = HealthKitDirectSourceState()
        state.apply(
            HealthKitDirectSource.windows(for: sleep, in: [.init(bundleID: app, types: [sleep], since: ended.since)]),
            at: until
        )
        state.noteLeftOut(app: app, start: ended.since)
        let back = until.addingTimeInterval(20 * 86400)
        let both = [ended, HealthKitDirectSource(bundleID: app, types: [sleep], since: back)]
        state.apply(HealthKitDirectSource.windows(for: sleep, in: both), at: back)
        #expect(state.gaps.map(\.end) == [back])
        #expect(!state.leavesOut(app: app, end: until.addingTimeInterval(86400)))
        #expect(state.leavesOut(app: app, end: back))
        #expect(state.leavesOut(app: app, end: until))
    }

    // MARK: - Workouts

    private static let zones = WorkoutHeartRateZones(source: .user, zones: [
        .init(zone: 1, lowBpm: nil, highBpm: 136.8, seconds: 310),
        .init(zone: 2, lowBpm: 136.8, highBpm: 147.6, seconds: 820),
        .init(zone: 3, lowBpm: 147.6, highBpm: 158.4, seconds: 940),
        .init(zone: 4, lowBpm: 158.4, highBpm: 169.2, seconds: 510),
        .init(zone: 5, lowBpm: 169.2, highBpm: nil, seconds: 120)
    ])

    private static func workout(_ number: Int, zones: WorkoutHeartRateZones? = zones) -> WorkoutIngestDTO {
        var workout = WorkoutIngestDTO(
            sportType: "running",
            startedAt: instant("2026-12-20T08:00:00Z"),
            endedAt: instant("2026-12-20T08:45:00Z"),
            externalId: "5B0E2C2A-0000-4000-8000-00000000000\(number)"
        )
        workout.heartRateZones = zones
        return workout
    }

    @Test("a workout goes out with its zones byte for byte, and its page reads them back")
    func workoutZones() throws {
        let body = try JSONEncoder.hlBatch.encode(WorkoutBatchPayload(workouts: [Self.workout(3)]))
        #expect(try Contract151.sent(body) == Contract151.request("workouts-batch-zones"))
        let detail: WorkoutListEntryDTO = try Contract151.answer("workout-detail-zones")
        #expect(detail.heartRateZones == Self.zones)
        #expect(WorkoutDetailView.resolvedZones(from: detail, apple: nil).count == 5)
    }

    private static func repository() throws -> WorkoutsRepository {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.9.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return try WorkoutsRepository(api: api, outbox: OutboxQueue(inMemory: true, currentOwnerProvider: { nil }))
    }

    /// Every batch that went out: its key, and per workout whether it had zones.
    private final class Batches: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [(key: String?, zones: [Bool])] = []

        /// `answer` gets the number of the batch and its workouts.
        init(_ answer: @escaping @Sendable (Int, Int) throws -> (Int, Data)) {
            MockURLProtocol.install { [self] request in
                let json = try JSONSerialization.jsonObject(with: SharingWire.bodyBytes(of: request) ?? Data()) as? [String: Any]
                let workouts = json?["workouts"] as? [[String: Any]] ?? []
                let number = lock.withLock {
                    sent.append((request.value(forHTTPHeaderField: "Idempotency-Key"), workouts.map { $0["heartRateZones"] != nil }))
                    return sent.count
                }
                let (status, body) = try answer(number, workouts.count)
                return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, body)
            }
        }

        var all: [(key: String?, zones: [Bool])] {
            lock.withLock { sent }
        }

        static func inserted(_ count: Int) -> Data {
            let entries = (0 ..< count).map { #"{"index":\#($0),"status":"inserted"}"# }.joined(separator: ",")
            return Data(#"{"data":{"processed":\#(count),"inserted":\#(count),"duplicates":0,"entries":[\#(entries)]},"error":null}"#.utf8)
        }
    }

    @Test("a server that keeps the workout and drops only its zones is done with it, and nothing goes out twice")
    func droppedZones() async throws {
        let batches = Batches { _, _ in try (200, Contract151.file("ahbatch/workouts-batch-zones-dropped.response.json")) }
        let answer = try await Self.repository().uploadBatch((1 ... 7).map { Self.workout($0) })
        #expect(batches.all.count == 1)
        #expect(throws: Never.self) { try WorkoutBatchAcceptance.validate(postedCount: 7, response: answer) }
        let enriched: WorkoutBatchResponseDTO = try Contract151.answer("ahbatch/workouts-batch-enrich")
        #expect(throws: Never.self) { try WorkoutBatchAcceptance.validate(postedCount: 1, response: enriched) }
    }

    @Test("a workout kept since the server lost the zones goes out without them")
    func zonesWithoutTheKey() throws {
        let suite = "zones-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(Self.workout(3).listed(defaults: defaults).heartRateZones == nil)
        KnownServerVersion.record(ServerVersionInfo(version: "1.52.0", features: [WorkoutHeartRateZones.capability]), defaults: defaults)
        #expect(Self.workout(3).listed(defaults: defaults).heartRateZones == Self.zones)
        // Two limits that are one after rounding are still zones to the server.
        let narrow = WorkoutHeartRateZones(source: .system, zones: [
            .init(zone: 1, lowBpm: nil, highBpm: 120, seconds: 60),
            .init(zone: 2, lowBpm: 120, highBpm: 120, seconds: 0),
            .init(zone: 3, lowBpm: 120, highBpm: nil, seconds: 30)
        ])
        #expect(narrow.sendable(defaults: defaults) == narrow)
    }

    @Test("a batch too large goes out in halves and reads as one answer")
    func tooLarge() async throws {
        let batches = Batches { _, count in
            try count > 2 ? (413, Contract151.file("ahbatch/measurements-batch-refused-413.response.json")) : (200, Batches.inserted(count))
        }
        let answer = try await Self.repository().uploadBatch((1 ... 5).map { Self.workout($0, zones: nil) })
        #expect(batches.all.map(\.zones.count) == [5, 2, 3, 1, 2])
        #expect(Set(batches.all.map(\.key)).count == 5)
        #expect(answer.processed == 5)
        #expect(Set(answer.entries.map(\.index)) == Set(0 ..< 5))
        #expect(throws: Never.self) { try WorkoutBatchAcceptance.validate(postedCount: 5, response: answer) }
    }

    @Test("the history is walked once more when the server begins to take zones, and only once")
    func walkForZones() throws {
        var state = WorkoutHRBackfillState(
            cursor: .init(startDate: .distantPast), isDone: true, nextExhaustionProbeAt: .distantFuture,
            serverSupportsEnrichment: true, enrichedCount: 7
        )
        state.walkAgainForZones()
        #expect(state.cursor == nil)
        #expect(state.isDue(now: .now))
        #expect(state.enrichedCount == 7)
        state.cursor = .init(startDate: .distantPast)
        state = try JSONDecoder().decode(WorkoutHRBackfillState.self, from: JSONEncoder().encode(state))
        state.walkAgainForZones()
        #expect(state.cursor != nil)
    }
}
