import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Server 1.51.0 (#215): the SpO2 and HRV day curve,
/// `GET /api/insights/intraday?kind=spo2|hrv`, behind `insights.vital-intraday`.
@Suite("Intraday vital — gate, wire contract, empty day", .serialized, .mockURLSession)
struct IntradayVitalTests {
    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.14.1",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private let hrvDay = #"""
    {"data":{
      "dateKey":"2026-12-05","timezone":"Europe/Berlin","kind":"hrv",
      "type":"HRV_RMSSD","source":"GARMIN","unit":"ms",
      "bucketMinutes":10,"resolution":"tenMin",
      "series":[
        {"startMinute":1290,"mean":27.5,"count":2,"min":23,"max":32},
        {"startMinute":1300,"mean":30,"count":2,"min":28,"max":32},
        {"startMinute":1310,"mean":31,"count":1}
      ]
    },"error":null}
    """#

    private let emptyDay = #"""
    {"data":{
      "dateKey":"2026-12-05","timezone":"Europe/Berlin","kind":"hrv",
      "type":null,"source":null,"unit":"ms",
      "bucketMinutes":10,"resolution":"tenMin","series":[]
    },"error":null}
    """#

    // MARK: - Gate (a 1.50 server changes nothing)

    @Test("Without insights.vital-intraday no page gets the block (1.50 server)")
    func gateClosedOnOlderServer() {
        #expect(IntradayVitalBlock.kind(for: .spo2, featureKeys: nil) == nil)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: nil) == nil)
        let server150 = ServerFeatureKeys.joined(["insights.chart-context", "daily.morning", "seizures.event-read"])
        #expect(IntradayVitalBlock.kind(for: .spo2, featureKeys: server150) == nil)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: server150) == nil)
    }

    @Test("With the key only the SpO2 and HRV pages get the block")
    func gateOpenOnlyForSpO2AndHRV() {
        let server151 = ServerFeatureKeys.joined(["insights.vital-intraday"])
        #expect(IntradayVitalBlock.kind(for: .spo2, featureKeys: server151) == .spo2)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: server151) == .hrv)
        #expect(IntradayVitalBlock.kind(for: .pulse, featureKeys: server151) == nil)
        #expect(IntradayVitalBlock.kind(for: .weight, featureKeys: server151) == nil)
        #expect(IntradayPulseBlock.isAvailable(for: .spo2) == false)
    }

    // MARK: - Wire

    @Test("An HRV day decodes with its statistic, source and the pulse chart's shape")
    func decodesHRVDay() async throws {
        let body = Data(hrvDay.utf8)
        let seen = SeenVitalURLs()
        MockURLProtocol.install { req in
            seen.record(req.url?.absoluteString ?? "")
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = IntradayVitalRepository(api: makeAPI())
        let day = try #require(try await repo.fetch(kind: .hrv, dateKey: "2026-12-05", todayKey: "2026-12-06"))
        #expect(day.type == "HRV_RMSSD")
        #expect(day.hrvStatistic == .rmssd)
        #expect(day.source == "GARMIN")
        #expect(day.series.count == 3)
        #expect(day.series[2].min == nil)
        #expect(day.hasCurve)
        let chart = day.chartDay
        #expect(chart.drawableBaseline == nil)
        #expect(chart.tension == nil)
        #expect(chart.grain == .tenMin)
        #expect(IntradayPulseMath.runs(chart.series, bucketMinutes: chart.bucketMinutes).count == 1)

        let url = try #require(seen.all().first)
        #expect(url.contains("/api/insights/intraday"))
        #expect(url.contains("kind=hrv"))
        #expect(url.contains("date=2026-12-05"))
        // A finished past day is read once.
        _ = try await repo.fetch(kind: .hrv, dateKey: "2026-12-05", todayKey: "2026-12-06")
        #expect(seen.all().count == 1)
        // Today is read without a date and again every time.
        _ = try await repo.fetch(kind: .spo2, dateKey: nil, todayKey: "2026-12-06")
        _ = try await repo.fetch(kind: .spo2, dateKey: nil, todayKey: "2026-12-06")
        #expect(seen.all().count == 3)
        #expect(seen.all()[1].contains("kind=spo2"))
        #expect(!seen.all()[1].contains("date="))
    }

    @Test("An empty series (no readings, or recovery module off) is an empty day, not an error")
    func emptySeriesIsEmptyDay() async throws {
        let body = Data(emptyDay.utf8)
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, body)
        }
        let repo = IntradayVitalRepository(api: makeAPI())
        let day = try #require(try await repo.fetch(kind: .hrv, dateKey: nil, todayKey: "2026-12-05"))
        #expect(day.series.isEmpty)
        #expect(day.type == nil)
        #expect(day.source == nil)
        #expect(day.hrvStatistic == nil)
        #expect(!day.hasCurve)
    }

    @Test("Fewer than three buckets is the not-enough state, like the web")
    func belowThreeBucketsHasNoCurve() {
        let two = IntradayVitalDTO(
            dateKey: "2026-12-05", timezone: "Europe/Berlin", kind: "spo2",
            type: "OXYGEN_SATURATION", source: "GARMIN", unit: "%",
            bucketMinutes: 60, resolution: "hourly",
            series: [.init(startMinute: 0, mean: 96, count: 1), .init(startMinute: 60, mean: 95, count: 1)]
        )
        #expect(!two.hasCurve)
        #expect(two.hrvStatistic == nil)
        #expect(two.chartDay.grain == .hourly)
    }

    @Test("SDNN and RMSSD each get their label, SpO2 none")
    func statisticLabels() {
        #expect(IntradayVitalBlock.statisticKey(.sdnn) != nil)
        #expect(IntradayVitalBlock.statisticKey(.rmssd) != nil)
        #expect(IntradayVitalBlock.statisticKey(nil) == nil)
    }

    // MARK: - No card for an empty opening day (web rule since 1.51)

    private func day(_ buckets: Int, type: String? = "HRV_RMSSD") -> IntradayVitalDTO {
        IntradayVitalDTO(
            dateKey: "2026-12-05", timezone: "Europe/Berlin", kind: "hrv",
            type: buckets == 0 ? nil : type, source: buckets == 0 ? nil : "GARMIN", unit: "ms",
            bucketMinutes: 10, resolution: "tenMin",
            series: (0 ..< buckets).map { .init(startMinute: $0 * 10, mean: 30, count: 1) }
        )
    }

    @Test("The day the card opens on with no sample, or a refused read, shows no card")
    func emptyOpeningDayHidesTheCard() {
        #expect(IntradayVitalStore.hidesCard(day: day(0), hasSettled: true, loadFailed: false, hasStepped: false))
        #expect(IntradayVitalStore.hidesCard(day: nil, hasSettled: true, loadFailed: false, hasStepped: false))
    }

    @Test("Stepped days, thin days, failures and the first load keep the card")
    func otherStatesKeepTheCard() {
        // Stepped onto an empty day: the navigator stays so the way back does too.
        #expect(!IntradayVitalStore.hidesCard(day: day(0), hasSettled: true, loadFailed: false, hasStepped: true))
        // One or two buckets: the "not enough readings" line, as before.
        #expect(!IntradayVitalStore.hidesCard(day: day(2), hasSettled: true, loadFailed: false, hasStepped: false))
        #expect(!IntradayVitalStore.hidesCard(day: day(6), hasSettled: true, loadFailed: false, hasStepped: false))
        // A transport error keeps its retry; before the first answer the spinner shows.
        #expect(!IntradayVitalStore.hidesCard(day: nil, hasSettled: true, loadFailed: true, hasStepped: false))
        #expect(!IntradayVitalStore.hidesCard(day: nil, hasSettled: false, loadFailed: false, hasStepped: false))
    }

    @Test("Update path: keys an earlier build stored keep the pages as they were until /api/version lists the key")
    func updatePathFollowsTheNextVersionProbe() throws {
        let name = "IntradayVitalTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // What a 1.7 build wrote against a 1.50 server.
        ServerFeatureKeys.record(["insights.chart-context", "daily.morning"], defaults: defaults)
        let before = ServerFeatureKeys.storedValue(defaults: defaults)
        #expect(IntradayVitalBlock.kind(for: .spo2, featureKeys: before) == nil)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: before) == nil)
        // The first probe after the server update opens both pages.
        ServerFeatureKeys.record(["insights.chart-context", "daily.morning", "insights.vital-intraday"], defaults: defaults)
        let after = ServerFeatureKeys.storedValue(defaults: defaults)
        #expect(IntradayVitalBlock.kind(for: .spo2, featureKeys: after) == .spo2)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: after) == .hrv)
        // A server rolled back to 1.50 closes them again.
        ServerFeatureKeys.record(["insights.chart-context"], defaults: defaults)
        #expect(IntradayVitalBlock.kind(for: .hrv, featureKeys: ServerFeatureKeys.storedValue(defaults: defaults)) == nil)
    }

    @Test("403, 404 and 422 resolve to nothing, never an error")
    func refusalsResolveToNil() async throws {
        for status in [403, 404, 422] {
            MockURLProtocol.install { req in
                (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data())
            }
            let repo = IntradayVitalRepository(api: makeAPI())
            #expect(try await repo.fetch(kind: .spo2, dateKey: nil, todayKey: "2026-12-05") == nil)
        }
    }
}

private final class SeenVitalURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [String] = []

    func record(_ url: String) {
        lock.lock()
        defer { lock.unlock() }
        urls.append(url)
    }

    func all() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}

// swiftlint:enable force_unwrapping
