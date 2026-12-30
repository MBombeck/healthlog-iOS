import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// `PersonalRecordsStore` enrichment contract tests.
///
/// Pins the view-model derivation pipeline that powers the redesigned
/// `PersonalRecordsScreen`: `enrichedRecords`, `heroRecord`,
/// `visibleRecords` (bucket-filtered), `streakRecords` (slot match),
/// `clearOnLogout` (also clears `selectedBucket`).
@Suite("PersonalRecordsStore — enrichment + bucket selection", .serialized, .mockURLSession)
@MainActor
struct PersonalRecordsStoreEnrichmentTests {
    private let now = Date(timeIntervalSince1970: 1_716_854_400) // 28 May 2024

    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.5.5",
            buildNumber: "1"
        )
        let kc = InMemoryKeychain()
        return APIClient(environment: env, keychain: kc, sessionConfiguration: .mock())
    }

    @Test("Enrichment maps DTO → PersonalRecord, classifies bucket, resolves kind")
    func enrichmentResolvesKindAndBucket() async {
        let dto = makeRecord(id: "weight.1", metricType: "WEIGHT", value: 78.2, achievedAt: now)
        let enriched = await PersonalRecordsStore.enrich(
            record: dto,
            previousValue: 81.0,
            provider: nil,
            now: now
        )
        #expect(enriched.kind == .weight)
        #expect(enriched.bucket == .week)
        #expect(enriched.previousValue == 81.0)
        // Delta absolute: 78.2 - 81.0 = -2.8; percent ≈ -3.45%.
        // `78.2 - 81.0` is `-2.799999999999997` in IEEE-754 double precision,
        // not exactly `-2.8` — so compare with tolerance (as the percent
        // assertion below already does). The raw double is the correct stored
        // value; `RecordCard.deltaLabel` formats it to 1 fraction digit ("-2,8")
        // and `deltaChip` only reads its sign, so the displayed celebration
        // value is correct. Rounding at the source would be wrong (format at
        // the display, not in the model).
        let expectedAbsolute = -2.8
        #expect(abs((enriched.delta?.absolute ?? 0) - expectedAbsolute) < 0.0001)
        #expect(abs((enriched.delta?.percent ?? 0) - (-2.8 / 81.0)) < 0.0001)
    }

    @Test("Unknown metric-type passes through with nil kind + empty sparkline")
    func enrichmentTolerantOfUnknownTypes() async {
        let dto = makeRecord(id: "x.1", metricType: "UNKNOWN_METRIC", value: 1, achievedAt: now)
        let enriched = await PersonalRecordsStore.enrich(
            record: dto,
            previousValue: nil,
            provider: nil,
            now: now
        )
        #expect(enriched.kind == nil)
        #expect(enriched.sparklineValues.isEmpty)
        #expect(enriched.peakIndex == nil)
        #expect(enriched.delta == nil) // No previous → "Neuer Rekord"
    }

    @Test("Hero pick prefers the most recent bucket (week beats all-time)")
    func heroPicksFreshestBucket() async {
        MockURLProtocol.install { req in
            let body = Data(#"{"data":[],"error":null}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = PersonalRecordsRepository(api: makeAPI())
        let freshThisWeek = makeRecord(id: "w1", metricType: "WEIGHT", value: 80, achievedAt: now)
        let staleAllTime = makeRecord(
            id: "w2",
            metricType: "ACTIVITY_STEPS",
            value: 23000,
            achievedAt: now.addingTimeInterval(-3 * 365 * 86400)
        )
        let derived = StubDerivedSource(records: [freshThisWeek, staleAllTime])
        let store = PersonalRecordsStore(
            repo: repo,
            derivedSource: derived,
            sparklineProvider: nil,
            clock: { now }
        )
        await store.load()
        #expect(store.heroRecord?.id == "w1")
    }

    @Test("visibleRecords narrows by selectedBucket downward-inclusive")
    func bucketFilter() async {
        MockURLProtocol.install { req in
            let body = Data(#"{"data":[],"error":null}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = PersonalRecordsRepository(api: makeAPI())
        let thisWeek = makeRecord(id: "w-this", metricType: "WEIGHT", value: 80, achievedAt: now)
        // A record from 6 months earlier — same year, different month.
        let calendar = Calendar.current
        let monthsBack = calendar.date(byAdding: .month, value: -6, to: now) ?? now
        let earlierYear = makeRecord(id: "w-year", metricType: "PULSE", value: 64, achievedAt: monthsBack)
        // 3 years back → falls to allTime.
        let allTime = makeRecord(id: "w-all", metricType: "HRV", value: 60, achievedAt: now.addingTimeInterval(-3 * 365 * 86400))
        let derived = StubDerivedSource(records: [thisWeek, earlierYear, allTime])
        let store = PersonalRecordsStore(
            repo: repo,
            derivedSource: derived,
            sparklineProvider: nil,
            clock: { now }
        )
        await store.load()
        // allTime selected → all three visible.
        store.selectedBucket = .allTime
        #expect(store.visibleRecords.count == 3)
        // week selected → only the week record visible.
        store.selectedBucket = .week
        #expect(store.visibleRecords.map(\.id) == ["w-this"])
    }

    @Test("Every catalog language keeps streaks in the rail and milestones, out of the grid")
    func streakSurfacing() async throws {
        let catalog = try ParityCatalog.load()
        let entry = try #require(catalog.strings["records.streak.slot %@ %lld"])
        let localizations = try #require(entry.localizations)
        #expect(localizations.keys.contains("ko"), "The localized streak regression must cover Korean")
        #expect(localizations.keys.contains("es"), "The localized streak regression must cover Spanish")
        MockURLProtocol.install { req in
            let body = Data(#"{"data":[],"error":null}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = PersonalRecordsRepository(api: makeAPI())
        let plain = makeRecord(id: "p1", metricType: "ACTIVITY_STEPS", value: 23000, achievedAt: now)
        // Read every translation directly so a new language cannot silently lose its streak marker.
        for language in localizations.keys.sorted() {
            let format = try #require(ParityCatalog.value(entry, language: language), "Missing streak slot for \(language)")
            let streak = PersonalRecordDTO(
                id: "s1",
                userId: "u1",
                metricType: "ACTIVITY_STEPS",
                metricSlot: String(format: format, "10,000", Int64(30)),
                direction: .max,
                value: 30,
                unit: "",
                achievedAt: now,
                sourceMeasurementId: nil,
                source: "HEALTHLOG_CLIENT",
                externalId: nil,
                createdAt: now
            )
            let derived = StubDerivedSource(records: [plain, streak])
            let store = PersonalRecordsStore(
                repo: repo,
                derivedSource: derived,
                sparklineProvider: nil,
                clock: { now }
            )
            await store.load()
            let enrichedStreak = try #require(store.enrichedRecords.first { $0.id == streak.id }, "\(language)")
            let grid = PersonalRecordsScreen.gridRecords(store.enrichedRecords)
            #expect(grid.map(\.id) == [plain.id], "\(language): only the plain record belongs in the grid")
            #expect(store.streakRecords.map(\.id) == [streak.id], "\(language): only the streak belongs in the rail")
            let milestoneIDs = Milestone.synthesise(from: [enrichedStreak]).map(\.id)
            #expect(milestoneIDs.contains("week-streak"), "\(language): a 30-day streak earns the week milestone")
            #expect(milestoneIDs.contains("month-streak"), "\(language): a 30-day streak earns the month milestone")
        }
    }

    @Test("clearOnLogout resets selectedBucket + enrichedRecords")
    func clearOnLogoutResetsBucket() async {
        MockURLProtocol.install { req in
            let body = Data(#"{"data":[],"error":null}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = PersonalRecordsRepository(api: makeAPI())
        let derived = StubDerivedSource(records: [
            makeRecord(id: "p1", metricType: "WEIGHT", value: 80, achievedAt: now)
        ])
        let store = PersonalRecordsStore(
            repo: repo,
            derivedSource: derived,
            sparklineProvider: nil,
            clock: { now }
        )
        await store.load()
        // Move OFF the new default (.week) so the logout reset is observable.
        store.selectedBucket = .allTime
        #expect(!store.enrichedRecords.isEmpty)
        store.clearOnLogout()
        #expect(store.enrichedRecords.isEmpty)
        // Logout resets to the new `.week` default, not `.allTime`.
        #expect(store.selectedBucket == .week)
    }

    // MARK: - TimeBucket pure helpers

    @Test("On New Year's Day last December's record is under this week and all time only")
    func newYearFilter() async throws {
        MockURLProtocol.install { req in
            let body = Data(#"{"data":[],"error":null}"#.utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        // A fixed calendar decides nothing here: the first of January 2027 is
        // a Friday, three days after the record, in every week start.
        let calendar = Calendar.current
        let newYear = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 12)))
        let record = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 12)))
        let store = PersonalRecordsStore(
            repo: PersonalRecordsRepository(api: makeAPI()),
            derivedSource: StubDerivedSource(records: [
                makeRecord(id: "steps", metricType: "ACTIVITY_STEPS", value: 21000, achievedAt: record)
            ]),
            sparklineProvider: nil,
            clock: { newYear }
        )
        await store.load()
        #expect(PersonalRecordsScreen.availableBuckets(store.enrichedRecords) == [.week, .allTime])
        for (bucket, shown) in [(TimeBucket.week, true), (.month, false), (.year, false), (.allTime, true)] {
            store.selectedBucket = bucket
            #expect(store.visibleRecords.isEmpty != shown, "\(bucket)")
        }
    }

    @Test("each record compares with the next older record of its own series")
    func previousValuesPerRecord() {
        let calendar = Calendar.current
        let recent = now
        let older = calendar.date(byAdding: .day, value: -30, to: now) ?? now
        let oldest = calendar.date(byAdding: .day, value: -90, to: now) ?? now
        let records: [PersonalRecordDTO] = [
            makeRecord(id: "w1", metricType: "WEIGHT", value: 78, achievedAt: recent),
            makeRecord(id: "w2", metricType: "WEIGHT", value: 80, achievedAt: older),
            makeRecord(id: "w3", metricType: "WEIGHT", value: 82, achievedAt: oldest)
        ]
        let map = PersonalRecordsStore.previousValuesByRecord(records: records)
        // Bughunt #11: before, every weight card read the one runner-up 80,
        // so the second showed +0 and the oldest the wrong sign.
        #expect(map["w1"] == 80)
        #expect(map["w2"] == 82)
        #expect(map["w3"] == nil)
    }

    @Test("workout slots under one metric type never compare across slots")
    func previousValuesPerSlot() {
        let older = now.addingTimeInterval(-30 * 86400)
        let records: [PersonalRecordDTO] = [
            makeRecord(
                id: "5k.new", metricType: "WALKING_RUNNING_DISTANCE", metricSlot: "running_5km_time",
                value: 1500, unit: "s", achievedAt: now
            ),
            makeRecord(
                id: "longest", metricType: "WALKING_RUNNING_DISTANCE", metricSlot: "running_longest",
                value: 21000, unit: "m", achievedAt: older
            ),
            makeRecord(
                id: "5k.old", metricType: "WALKING_RUNNING_DISTANCE", metricSlot: "running_5km_time",
                value: 1560, unit: "s", achievedAt: older.addingTimeInterval(-86400)
            )
        ]
        let map = PersonalRecordsStore.previousValuesByRecord(records: records)
        #expect(map["5k.new"] == 1560)
        #expect(map["longest"] == nil)
        #expect(map["5k.old"] == nil)
    }

    @Test("a new best under half a percent above the last says its size, never +0 %")
    func deltaUnderOnePercent() {
        let tiny = RecordCard.deltaLabel(delta: PersonalRecord.Delta(absolute: 12, percent: 12.0 / 12987))
        #expect(!tiny.contains("%"))
        #expect(tiny.hasPrefix("+12"))
        let clear = RecordCard.deltaLabel(delta: PersonalRecord.Delta(absolute: 500, percent: 0.05))
        #expect(clear.contains("5"))
        #expect(clear.contains("%"))
    }

    @Test("MetricTypeKindResolver maps canonical types + tolerates unknowns")
    func resolverHandlesCanonicalAndUnknown() {
        #expect(MetricTypeKindResolver.kind(forMetricType: "WEIGHT") == .weight)
        #expect(MetricTypeKindResolver.kind(forMetricType: "BLOOD_PRESSURE_SYS") == .bloodPressure)
        #expect(MetricTypeKindResolver.kind(forMetricType: "FLIGHTS_CLIMBED") == .flightsClimbed)
        #expect(MetricTypeKindResolver.kind(forMetricType: "TIME_IN_DAYLIGHT") == .timeInDaylight)
        #expect(MetricTypeKindResolver.kind(forMetricType: "ACTIVITY_STEPS") == .steps)
        #expect(MetricTypeKindResolver.kind(forMetricType: "SLEEP_DURATION") == .sleep)
        #expect(MetricTypeKindResolver.kind(forMetricType: "UNKNOWN_FUTURE") == nil)
    }

    // MARK: - Fixtures

    private func makeRecord(
        id: String,
        metricType: String,
        metricSlot: String? = nil,
        value: Double,
        unit: String = "",
        achievedAt: Date
    ) -> PersonalRecordDTO {
        PersonalRecordDTO(
            id: id,
            userId: "u1",
            metricType: metricType,
            metricSlot: metricSlot,
            direction: .max,
            value: value,
            unit: unit,
            achievedAt: achievedAt,
            sourceMeasurementId: nil,
            source: "TEST",
            externalId: nil,
            createdAt: achievedAt
        )
    }

    private final class StubDerivedSource: PersonalRecordsDerivedSource, @unchecked Sendable {
        let records: [PersonalRecordDTO]

        init(records: [PersonalRecordDTO]) {
            self.records = records
        }

        func derivedRecords(
            metricTypeFilter: String?,
            excluding serverMetricTypes: Set<String>
        ) async -> [PersonalRecordDTO] {
            records.filter { !serverMetricTypes.contains($0.metricType) }
        }
    }
}

// swiftlint:enable force_unwrapping
