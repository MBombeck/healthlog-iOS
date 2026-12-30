import AppIntents
import Foundation
@testable import HealthLog
import Testing

/// #319: the two "latest value" intents and the card after a save.
@Suite("Latest value: read intents and saved-value snippet (#319)")
@MainActor
struct LatestValueIntentTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static func day(_ ago: Int) -> Date {
        now.addingTimeInterval(TimeInterval(-ago * 86400))
    }

    private static func weight(_ kilograms: Double, daysAgo: Int) -> HealthLog.Measurement {
        HealthLog.Measurement(
            id: "w-\(daysAgo)", kind: .weight, recordedAt: day(daysAgo), value: .scalar(kilograms), source: .manual
        )
    }

    private static func storedWeight(_ points: [(Double, Int)]) -> WidgetSnapshot.MetricGlance {
        WidgetSnapshot.MetricGlance(
            kindRaw: MetricKind.weight.rawValue, title: "Weight", symbol: "scalemass", formattedValue: "0", unit: "kg",
            recordedAt: day(points.last?.1 ?? 0), trend: points.map { .init(date: day($0.1), value: $0.0) }
        )
    }

    // MARK: - The reading

    @Test("The newest row wins, whatever the order, and comes in the account's unit")
    func newestInAccountUnit() throws {
        let rows = [Self.weight(71, daysAgo: 3), Self.weight(70, daysAgo: 0), Self.weight(72, daysAgo: 5)]
        let reading = try #require(LatestValue.reading(
            rows: rows, units: UnitPreferences(weight: .lb), stored: [], now: Self.now, calendar: Self.calendar
        ))
        #expect(abs(reading.value - 70 * UnitPreferences.kgToLb) < 0.001)
        #expect(reading.diastolic == nil)
        #expect(reading.glance.recordedAt == Self.day(0))
        #expect(reading.glance.unit == WeightUnit.lb.unitSuffix)
        #expect(reading.glance.trend.map(\.value) == [72, 71, 70])
    }

    @Test("Blood pressure hands over both numbers")
    func bloodPressurePair() throws {
        let row = HealthLog.Measurement(
            id: "bp", kind: .bloodPressure, recordedAt: Self.now,
            value: .bloodPressure(systolic: 128, diastolic: 82), source: .manual
        )
        let reading = try #require(LatestValue.reading(rows: [row], units: .standard, stored: [], now: Self.now))
        #expect(reading.value == 128)
        #expect(reading.diastolic == 82)
        #expect(reading.glance.formattedValue == "128/82")
        let entity = LatestValueEntity(reading)
        #expect(entity.value == 128)
        #expect(entity.diastolic == 82)
        #expect(entity.unit == "mmHg")
        #expect(entity.date == Self.now)
    }

    @Test("The line covers seven days, stored days fill the gaps, older ones go")
    func sevenDays() throws {
        let stored = Self.storedWeight([(75, 9), (74, 7), (73, 6), (72, 2)])
        let reading = try #require(LatestValue.reading(
            rows: [Self.weight(70, daysAgo: 0)], units: .standard, stored: [stored], now: Self.now, calendar: Self.calendar
        ))
        #expect(reading.glance.trend.map(\.value) == [73, 72, 70])
    }

    @Test("No rows, no reading")
    func noRows() {
        #expect(LatestValue.reading(rows: [], units: .standard, stored: [], now: Self.now) == nil)
    }

    @Test("Custom metric: rows without a value are skipped, one point per day, a renamed unit starts a new line")
    func customReading() throws {
        func entry(_ value: Double?, _ daysAgo: Int, hour: Int = 0, unit: String = "points") -> CustomMetricEntryDTO {
            let at = Self.day(daysAgo).addingTimeInterval(TimeInterval(-hour * 3600))
            return CustomMetricEntryDTO(
                id: "e-\(daysAgo)-\(hour)", customMetricId: "cm", value: value, unit: unit,
                measuredAt: ISO8601DateFormatter.fractional.string(from: at)
            )
        }
        let metric = CustomMetricEntity(id: "cm", name: "Grip", unit: "points", decimals: 1)
        let reading = try #require(LatestValue.reading(
            entries: [entry(nil, 0), entry(5, 1), entry(9, 1, hour: 2), entry(4, 3), entry(400, 4, unit: "g")],
            metric: metric, now: Self.now, calendar: Self.calendar
        ))
        #expect(reading.value == 5)
        #expect(reading.glance.title == "Grip")
        #expect(reading.glance.formattedValue == CustomMetricFormat.number(5, decimals: 1))
        #expect(reading.glance.trend.map(\.value) == [4, 5])
    }

    // MARK: - After a save

    @Test("The card after a save continues the stored line; on a locked iPhone it has no history")
    func savedSnippet() throws {
        let stored = [Self.storedWeight([(73, 6), (72, 2)])]
        let saved = Self.weight(70, daysAgo: 0)
        let open = try #require(LatestValue.savedGlance(
            saved, units: .standard, stored: stored, isLocked: false, now: Self.now, calendar: Self.calendar
        ))
        #expect(open.trend.map(\.value) == [73, 72, 70])
        let locked = try #require(LatestValue.savedGlance(
            saved, units: .standard, stored: stored, isLocked: true, now: Self.now, calendar: Self.calendar
        ))
        #expect(locked.trend.map(\.value) == [70])
        #expect(locked.formattedValue == open.formattedValue)
    }

    // MARK: - Outcomes

    @Test("Signed out: the sign-in answer and no request")
    func signedOut() async throws {
        let (api, deps) = try Self.harness(.offline, signedIn: false)
        #expect(await LatestValue.run(kind: .weight, deps: deps, stored: []) == .signedOut)
        let metric = CustomMetricEntity(id: "cm", name: "Grip", unit: "", decimals: nil)
        #expect(await LatestValue.run(metric: metric, deps: deps) == .signedOut)
        #expect(await api.paths.isEmpty)
    }

    @Test("Glucose switched off: says so and reads nothing")
    func glucoseOff() async throws {
        let suite = "latest-value-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mirror = ModuleStateMirror(defaults: defaults)
        mirror.write(modules: ["glucose": false])
        let (api, deps) = try Self.harness(.offline)
        #expect(await LatestValue.run(kind: .glucose, deps: deps, stored: [], modules: mirror) == .moduleOff(.glucose))
        #expect(await api.paths.isEmpty)
    }

    @Test("A failed read is not \"no value\"")
    func failedRead() async throws {
        let (_, deps) = try Self.harness(.offline)
        let outcome = await LatestValue.run(kind: .weight, deps: deps, stored: [])
        #expect(outcome == .unavailable)
        #expect(outcome.resource.key == "intents.latestValue.unavailable")
        #expect(outcome.reading == nil)
    }

    @Test("Nothing recorded, and a deleted custom metric, each have their own answer")
    func emptyAndGone() async throws {
        let (_, deps) = try Self.harness(.json(#"{"measurements":[],"entries":[]}"#))
        #expect(await LatestValue.run(kind: .weight, deps: deps, stored: []).resource.key == "intents.latestValue.empty")
        let metric = CustomMetricEntity(id: "cm", name: "Grip", unit: "", decimals: nil)
        #expect(await LatestValue.run(metric: metric, deps: deps) == .empty(title: "Grip"))

        let (_, gone) = try Self.harness(.fail(.server(status: 404, code: nil, message: "")))
        #expect(await LatestValue.run(metric: metric, deps: gone) == .customMetric(.metricGone))
    }

    @Test("A found value answers with name, value, unit and time")
    func foundAnswer() async throws {
        let (api, deps) = try Self.harness(.json("""
        {"measurements":[{"id":"m-1","type":"WEIGHT","value":72.4,"measuredAt":"2027-01-15T08:00:00.000Z","source":"MANUAL"}]}
        """))
        let outcome = await LatestValue.run(kind: .weight, deps: deps, stored: [])
        #expect(outcome.reading?.value == 72.4)
        #expect(outcome.resource.key == "intents.latestValue.answer")
        #expect(await api.paths == ["/api/measurements"])
    }

    // MARK: - Contract

    @Test("Both intents ask for Face ID or the passcode and stay in the background")
    func authentication() {
        #expect(GetLatestValueIntent.authenticationPolicy == .requiresAuthentication)
        #expect(GetLatestCustomValueIntent.authenticationPolicy == .requiresAuthentication)
        #expect(GetLatestValueIntent.openAppWhenRun == false)
        #expect(GetLatestCustomValueIntent.openAppWhenRun == false)
    }

    @Test("The kinds are the ones that can be logged, plus blood pressure")
    func kinds() {
        #expect(Set(LatestValueKindAppEnum.allCases.map(\.domainKind))
            == Set(MeasurableKindAppEnum.allCases.map(\.domainKind)).union([.bloodPressure]))
        #expect(LatestValueKindAppEnum.caseDisplayRepresentations.count == LatestValueKindAppEnum.allCases.count)
    }

    // MARK: - Harness

    private static func harness(
        _ answer: LatestValueStubAPI.Answer,
        signedIn: Bool = true
    ) throws -> (LatestValueStubAPI, IntentDependencies.Resolved) {
        let keychain = InMemoryKeychain()
        if signedIn { try keychain.setString("test-bearer", forKey: KeychainKey.authToken) }
        let api = LatestValueStubAPI(answer: answer)
        let outbox = try OutboxQueue(inMemory: true)
        return (api, IntentDependencies.Resolved(
            keychain: keychain,
            api: api,
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox)
        ))
    }
}

private actor LatestValueStubAPI: APIClientProtocol {
    enum Answer {
        case offline
        case fail(HLError)
        case json(String)
    }

    private let answer: Answer
    private(set) var paths: [String] = []

    init(answer: Answer) {
        self.answer = answer
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        paths.append(request.path)
        switch answer {
        case .offline: throw HLError.offline
        case let .fail(error): throw error
        case let .json(text): return try JSONDecoder.hlDefault.decode(T.self, from: Data(text.utf8))
        }
    }

    func sendVoid(_: APIRequest<EmptyPayload>) async throws {}

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.unknown("download not stubbed")
    }
}
