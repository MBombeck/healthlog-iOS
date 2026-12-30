import Foundation
@testable import HealthLog
import os
import Testing

// swiftlint:disable force_unwrapping

/// The nutrient reader cuts its days in the account zone. The window the sweep
/// compares them with has to be cut there too: worked out in the phone's zone,
/// an evening west of the account zone asked for a day the read never covered,
/// took it for deleted and replaced its total with 0.
@Suite("Nutrient sweep away from the account zone", .serialized, .isolatedSkipRegister, .mockURLSession)
struct NutrientAccountZoneTests {
    /// The account zone lies east of the phone, as on a trip to the west: the
    /// tests' phone zone is the machine's, so the account sits at UTC+14.
    private static let accountZone = TimeZone(identifier: "Pacific/Kiritimati")!
    private static let water = "HKQuantityTypeIdentifierDietaryWater"
    private static let start = Date(timeIntervalSince1970: 1_783_000_000)

    private func keychain() throws -> InMemoryKeychain {
        let keychain = InMemoryKeychain()
        try keychain.setString("bearer-abc", forKey: KeychainKey.authToken)
        try keychain.setString("user-123", forKey: KeychainKey.userID)
        return keychain
    }

    private func isolatedDefaults() -> @Sendable () -> UserDefaults {
        let suite = "nutrient.zone.tests.\(UUID().uuidString)"
        return { UserDefaults(suiteName: suite)! }
    }

    private func sweep(
        _ reader: ZonedWater,
        at now: Date,
        keychain: InMemoryKeychain,
        defaults: @escaping @Sendable () -> UserDefaults,
        dayTotals: DayTotalLedger
    ) async {
        let api = APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.4",
                buildNumber: "1"
            ),
            keychain: keychain,
            sessionConfiguration: .mock()
        )
        await NutrientDailySyncCoordinator(
            statisticsService: reader,
            api: api,
            keychain: keychain,
            isModuleEnabled: { true },
            clock: { now },
            defaultsProvider: defaults,
            dayTotals: dayTotals
        ).sync()
    }

    private func recordPosts() -> PostedNutrients {
        let posted = PostedNutrients()
        MockURLProtocol.install { req in
            let count = posted.record(req)
            let entries = (0 ..< count).map { #"{"index":\#($0),"status":"updated"}"# }.joined(separator: ",")
            let json = #"{"data":{"processed":\#(count),"inserted":0,"updated":\#(count),"skipped":[],"entries":[\#(entries)]},"error":null}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
        }
        return posted
    }

    @Test("a day with water keeps its total whatever hour the app is opened")
    func noFalseZero() async throws {
        let posted = recordPosts()
        let keychain = try keychain()
        let defaults = isolatedDefaults()
        let dayTotals = DayTotalLedger.onDevice()
        let reader = ZonedWater(zone: Self.accountZone, identifier: Self.water)
        // Three days, once an hour: every distance between the two midnights.
        for hour in 0 ..< 72 {
            await sweep(
                reader,
                at: Self.start.addingTimeInterval(Double(hour) * 3600),
                keychain: keychain,
                defaults: defaults,
                dayTotals: dayTotals
            )
        }
        #expect(posted.entries.contains { $0.amount > 0 })
        #expect(posted.entries.filter { $0.amount == 0 }.map(\.day) == [])
    }

    @Test("a day really emptied inside the window still goes out as 0")
    func deletedDayStillCorrected() async throws {
        let posted = recordPosts()
        let keychain = try keychain()
        let defaults = isolatedDefaults()
        let dayTotals = DayTotalLedger.onDevice()
        let reader = ZonedWater(zone: Self.accountZone, identifier: Self.water)
        await sweep(reader, at: Self.start, keychain: keychain, defaults: defaults, dayTotals: dayTotals)
        let yesterday = reader.key(Self.start.addingTimeInterval(-86400))
        reader.empty(yesterday)
        await sweep(reader, at: Self.start.addingTimeInterval(60), keychain: keychain, defaults: defaults, dayTotals: dayTotals)
        #expect(posted.entries.filter { $0.amount == 0 }.map(\.day) == [yesterday])
    }

    /// The update path: 1.7.3 left a finished sweep. The server keeps the last
    /// total it is sent, so an update must not post older days a second time.
    @Test("an update sends no day older than the normal window")
    func updateReadsNoOlderDay() async throws {
        let posted = recordPosts()
        let keychain = try keychain()
        let defaults = isolatedDefaults()
        let dayTotals = DayTotalLedger.onDevice()
        let partition = HealthKitBackfillWindowStore.partitionToken(for: "user-123")
        defaults().set(true, forKey: NutrientDailySyncCoordinator.backfillDoneKeyPrefix + partition)
        defaults().set(Self.start.addingTimeInterval(-3600), forKey: NutrientDailySyncCoordinator.lastSweepEndKeyPrefix + partition)
        let reader = ZonedWater(zone: Self.accountZone, identifier: Self.water)
        let oldest = reader.key(Self.start.addingTimeInterval(-2 * 86400))

        await sweep(reader, at: Self.start, keychain: keychain, defaults: defaults, dayTotals: dayTotals)
        #expect(posted.entries.contains { $0.amount > 0 })
        #expect(posted.entries.map(\.day).filter { $0 < oldest } == [])
    }

    /// The first sweep of an account with days already in the ledger, while
    /// Apple Health still fills up and shows some of them only.
    @Test("the wide first sweep never sets an older day to 0", arguments: [true, false])
    func wideSweepTakesNothingAway(newestFirst: Bool) async throws {
        let posted = recordPosts()
        let keychain = try keychain()
        let defaults = isolatedDefaults()
        let dayTotals = DayTotalLedger.onDevice()
        let partition = HealthKitBackfillWindowStore.partitionToken(for: "user-123")
        defaults().set(Self.start.addingTimeInterval(-6 * 3600), forKey: NutrientDailySyncCoordinator.lastSweepEndKeyPrefix + partition)
        let reader = ZonedWater(zone: Self.accountZone, identifier: Self.water)
        let days = (0 ..< 30).map { reader.key(Self.start.addingTimeInterval(Double(-$0) * 86400)) }
        let ledger = NutrientDayTotals(defaults: defaults(), ledger: dayTotals, ownerID: "user-123")
        ledger.rememberStored(
            days.map { NutrientIntakeEntryDTO(day: $0, nutrient: .water, unit: "ml", amount: 1500) }, now: Self.start
        )
        let known = ledger.postedDays
        let shown = newestFirst ? Set(days.prefix(3)) : Set(days.suffix(20))
        for day in days where !shown.contains(day) {
            reader.empty(day)
        }

        await sweep(reader, at: Self.start, keychain: keychain, defaults: defaults, dayTotals: dayTotals)
        #expect(posted.entries.contains { $0.amount > 0 })
        #expect(posted.entries.filter { $0.amount == 0 }.map(\.day) == [])
        #expect(known.subtracting(ledger.postedDays) == [], "the days stay remembered")
    }

    @Test("the wide sweep still corrects a day emptied inside the normal window")
    func wideSweepCorrectsYesterday() async throws {
        let posted = recordPosts()
        let keychain = try keychain()
        let defaults = isolatedDefaults()
        let dayTotals = DayTotalLedger.onDevice()
        let reader = ZonedWater(zone: Self.accountZone, identifier: Self.water)
        let yesterday = reader.key(Self.start.addingTimeInterval(-86400))
        NutrientDayTotals(defaults: defaults(), ledger: dayTotals, ownerID: "user-123").rememberStored(
            [NutrientIntakeEntryDTO(day: yesterday, nutrient: .water, unit: "ml", amount: 1500)], now: Self.start
        )
        reader.empty(yesterday)
        await sweep(reader, at: Self.start, keychain: keychain, defaults: defaults, dayTotals: dayTotals)
        #expect(posted.entries.filter { $0.amount == 0 }.map(\.day) == [yesterday])
    }
}

/// Water on every day, cut in `zone` like the real reader.
private final class ZonedWater: NutrientDailyRowsProviding, @unchecked Sendable {
    private let calendar: Calendar
    private let identifier: String
    private let emptied = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    init(zone: TimeZone, identifier: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
        self.identifier = identifier
    }

    func key(_ date: Date) -> String {
        CalendarDate.key(forPicked: date, calendar: calendar)
    }

    func empty(_ day: String) {
        emptied.withLock { _ = $0.insert(day) }
    }

    func dayCalendar() async -> Calendar {
        calendar
    }

    func dailyRows(
        forNutrientIdentifier identifier: String,
        wireUnit: String,
        from: Date,
        to: Date
    ) async throws -> [HealthKitDailyStatRow] {
        guard identifier == self.identifier else { return [] }
        let gone = emptied.withLock { $0 }
        var rows: [HealthKitDailyStatRow] = []
        var day = calendar.startOfDay(for: from)
        while day <= to {
            if !gone.contains(key(day)) {
                rows.append(HealthKitDailyStatRow(hkIdentifier: identifier, dayStart: day, dayKey: key(day), value: 1500, unit: wireUnit))
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return rows
    }
}

private final class PostedNutrients: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [NutrientIntakeEntryDTO] = []

    var entries: [NutrientIntakeEntryDTO] {
        lock.withLock { all }
    }

    func record(_ request: URLRequest) -> Int {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let read = stream.read(&buffer, maxLength: buffer.count), read > 0 {
                data.append(contentsOf: buffer[0 ..< read])
            }
        }
        let batch = try? JSONDecoder().decode(NutrientBatchRequestDTO.self, from: data)
        lock.withLock { all += batch?.entries ?? [] }
        return batch?.entries.count ?? 0
    }
}

// swiftlint:enable force_unwrapping
