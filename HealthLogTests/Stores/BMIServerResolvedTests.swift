import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// HealthLog#1976 (#226) — BMI reads like weight, from fields the server
/// resolves. The Home tile showed 17.9 (a stored Apple Health
/// `BODY_MASS_INDEX` row), the BMI page 18.4 (`digest.bmi`, under a
/// "30-day average" heading).
///
/// - Home tile: `dashboard/summary` `metrics[bmi]`.
/// - BMI page, latest reading: `insights/targets` `BMI.current`, dated with the
///   summary card's `updatedAt`.
/// - BMI page, 30-day figure: `insights/targets` `BMI.average30`.
///
/// Real `APIClient` + `MockURLProtocol` stub for the store paths.
@Suite("BMI reads the server's resolved fields (HealthLog#1976)", .serialized, .mockURLSession)
struct BMIServerResolvedTests {
    private static let now = Date(timeIntervalSince1970: 1_765_000_000)
    private static let weighedAt = now.addingTimeInterval(-3 * 3600)

    @MainActor
    private func makeAPIClient() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.2",
            buildNumber: "1"
        )
        let kc = InMemoryKeychain()
        try? kc.setString("token", forKey: KeychainKey.authToken)
        return APIClient(environment: env, keychain: kc, sessionConfiguration: .mock())
    }

    private static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    /// The wide page carries Apple Health's own BMI row, 17.9, newer than the
    /// weigh-in: exactly what the tile used to show.
    private static var widePageWithAppleHealthBMI: Data {
        Data(("{\"data\":{\"measurements\":[{\"id\":\"hk-bmi\",\"type\":\"BODY_MASS_INDEX\",\"value\":17.9,"
                + "\"measuredAt\":\"" + iso(now.addingTimeInterval(-600)) + "\"}]}}").utf8)
    }

    /// Records every request; answers each with the wide page.
    @MainActor
    private func installWidePage() -> RequestLog {
        let log = RequestLog()
        let payload = Self.widePageWithAppleHealthBMI
        MockURLProtocol.install { request in
            log.append(request.url?.absoluteString ?? "")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, payload)
        }
        return log
    }

    private static func summary(bmi: Double?, updatedAt: Date? = weighedAt) -> DashboardSummary {
        let metrics: [DashboardMetric] = bmi.map { value in
            [DashboardMetric(
                id: "bmi",
                kind: .bmi,
                title: "BMI",
                latestValue: value,
                secondaryValue: nil,
                unit: "kg/m²",
                trend: .down,
                sparkline: [18.7, 18.6, 18.5, value],
                updatedAt: updatedAt
            )]
        } ?? []
        return DashboardSummary(
            greeting: Greeting(salutation: "Hi", date: now),
            compliance: ComplianceSnapshot(scheduledToday: 0, takenToday: 0),
            highlightInsight: nil,
            metrics: metrics,
            lastUpdated: now
        )
    }

    private static func targets(current: Double?, average30: Double?) -> InsightsTargetsResponseDTO {
        InsightsTargetsResponseDTO(
            targets: [InsightsMetricStatusBMITests.bmiRow(current: current, average30: average30, category: "Underweight")],
            pageSummary: .init(targetsMetThisWeek: 0, totalTargets: 1, streakHighlight: nil),
            bpDiastolic: nil,
            profile: nil
        )
    }

    private static func appleHealthRow(_ value: Double) -> HealthLog.Measurement {
        HealthLog.Measurement(id: "hk-bmi", kind: .bmi, recordedAt: now.addingTimeInterval(-600), value: .scalar(value))
    }

    // MARK: - One server answer, one number

    @Test("tile and page show the same current BMI; the page's 30-day figure is average30")
    @MainActor
    func tileAndPageAgree() async throws {
        let api = makeAPIClient()
        let measurementsRepo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = DashboardStore(repo: DashboardRepository(api: api))
        let log = installWidePage()
        let summary = Self.summary(bmi: 18.4)
        let targets = Self.targets(current: 18.4, average30: 18.2)
        store.seedSummaryForTesting(summary)

        await store.refreshMetricStates(kinds: [.bmi], measurementsRepo: measurementsRepo, rangeDays: 30, now: Self.now)

        guard case let .ready(tileLatest, _) = store.metricStates[.bmi] else {
            Issue.record("Expected a resolved BMI tile, got \(String(describing: store.metricStates[.bmi]))")
            return
        }
        let page = try #require(ChartDetailStore.bmiLatestPoint(
            server: ChartDetailStore.serverBMILatest(targets: targets, summary: summary),
            derived: Self.appleHealthRow(17.9)
        ))
        #expect(tileLatest.primaryValue == 18.4, "The tile reads the summary card, not Apple Health's 17.9.")
        #expect(page.value == tileLatest.primaryValue, "Tile and page show the same current BMI.")
        #expect(page.at == tileLatest.recordedAt, "Both are dated with the weight card's instant.")
        #expect(
            try MetricDisplay(metric: summary.metrics[0], dataState: #require(store.metricStates[.bmi]), now: Self.now).valueText
                == MetricDisplay(metric: summary.metrics[0], dataState: .unknown, now: Self.now).valueText,
            "The resolved tile paints exactly the summary's value."
        )
        let card = InsightsMetricStatusDescriptor.build(
            kind: .bmi,
            digest: ComprehensiveDigest(bmi: 17.9, bmiClassification: .underweight),
            target: targets.targets.first,
            latestValue: page.value
        )
        #expect(card.headlineValue == 18.2.formatted(.number.precision(.fractionLength(1))))
        #expect(!log.urls.contains { $0.contains("type=BODY_MASS_INDEX") }, "No kind-scoped BODY_MASS_INDEX read any more.")
    }

    // MARK: - Server 1.50, before the patch

    /// The 1.50.0 shapes: the summary BMI card (computeBmi, `trendWindowDays`
    /// null) and the targets BMI row with `current` and `average30`. Both
    /// fields already exist there, so the app reads them as is.
    @Test("a 1.50 summary and targets payload drive tile, latest and mean")
    @MainActor
    func server150Payloads() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601WithFractional
        let card = try decoder.decode(DashboardMetric.self, from: Data("""
        {"id":"bmi","kind":"bmi","titleKey":"dashboard.metric.title.bmi","unitKey":"dashboard.metric.unit.bmi",
         "latestValue":18.4,"secondaryValue":null,"trend":"flat","sparkline":[18.5,18.4],
         "updatedAt":"\(Self.iso(Self.weighedAt))","trendWindowDays":null}
        """.utf8))
        let targets = try JSONDecoder().decode(InsightsTargetsResponseDTO.self, from: Data("""
        {"targets":[{"type":"BMI","label":"BMI","current":18.4,"average30":18.2,"trend":"stable","unit":"kg/m²",
          "range":{"min":18.5,"max":24.9},"classification":{"category":"Underweight","color":"var(--warning)"},
          "source":"WHO","daysInRange7d":0,"daysLogged7d":2,"daysInRange30d":0,"daysLogged30d":9,
          "lastMetGoalAt":null,"streakDays":0,"insufficientData":false,"consistency7d":["out","out"]}],
         "pageSummary":{"targetsMetThisWeek":0,"totalTargets":1,"streakHighlight":null},
         "bpDiastolic":null,"profile":null}
        """.utf8))
        #expect(card.kind == .bmi)
        let tile = DashboardStore.bmiTileState(card: card, now: Self.now)
        #expect(tile.latestMeasurement?.primaryValue == 18.4)
        let summary = DashboardSummary(
            greeting: Greeting(salutation: "Hi", date: Self.now),
            compliance: ComplianceSnapshot(scheduledToday: 0, takenToday: 0),
            highlightInsight: nil,
            metrics: [card],
            lastUpdated: Self.now
        )
        let page = ChartDetailStore.bmiLatestPoint(
            server: ChartDetailStore.serverBMILatest(targets: targets, summary: summary),
            derived: Self.appleHealthRow(17.9)
        )
        #expect(page?.value == 18.4)
        let descriptor = InsightsMetricStatusDescriptor.build(
            kind: .bmi,
            digest: nil,
            target: targets.targets.first,
            latestValue: nil
        )
        #expect(descriptor.headlineValue == 18.2.formatted(.number.precision(.fractionLength(1))))
        #expect(descriptor.chipLabel != nil)
    }

    /// No height on the profile: 1.50 leaves out both the summary card and the
    /// targets row. Nothing pretends: the tile is empty, the page keeps the
    /// weight-derived latest point, the 30-day card has no mean.
    @Test("without the server's BMI the tile is empty, the page keeps its own latest point, no mean")
    @MainActor
    func withoutServerBMI() async throws {
        let api = makeAPIClient()
        let measurementsRepo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = DashboardStore(repo: DashboardRepository(api: api))
        _ = installWidePage()
        store.seedSummaryForTesting(Self.summary(bmi: nil))

        await store.refreshMetricStates(kinds: [.bmi], measurementsRepo: measurementsRepo, rangeDays: 30, now: Self.now)

        #expect(store.metricStates[.bmi] == .empty(reason: .noData), "Apple Health's row is no fallback for the tile.")
        let noRow = InsightsTargetsResponseDTO(
            targets: [],
            pageSummary: .init(targetsMetThisWeek: 0, totalTargets: 0, streakHighlight: nil),
            bpDiastolic: nil,
            profile: nil
        )
        #expect(ChartDetailStore.serverBMILatest(targets: noRow, summary: store.summary) == nil)
        #expect(ChartDetailStore.bmiLatestPoint(server: nil, derived: Self.appleHealthRow(17.9))?.value == nil)
        #expect(InsightsMetricStatusDescriptor.build(kind: .bmi, digest: nil, target: nil, latestValue: 17.9)
            .headlineValue == nil)
    }

    @Test("a server value without a summary date takes the derived point's instant")
    func serverValueDatedByDerivedPoint() throws {
        let derived = Self.appleHealthRow(17.9)
        let point = try #require(ChartDetailStore.bmiLatestPoint(
            server: .init(value: 18.4, at: nil),
            derived: derived
        ))
        #expect(point.value == 18.4)
        #expect(point.at == derived.recordedAt)
        #expect(ChartDetailStore.bmiLatestPoint(server: .init(value: 18.4, at: nil), derived: nil)?.value == nil)
    }

    // MARK: - Update path

    /// An installation updated from a build that derived the tile from the
    /// stored rows holds `.ready(17.9)`; the sticky rule would keep any
    /// `.ready`. The next pass replaces it with the summary's value, and every
    /// later summary moves it again without another pass.
    @Test("a cached tile value from the stored rows is not shown any more")
    @MainActor
    func cachedTileValueIsReplaced() async throws {
        let api = makeAPIClient()
        let measurementsRepo = try MeasurementsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        let store = DashboardStore(repo: DashboardRepository(api: api))
        _ = installWidePage()
        store.metricStates[.bmi] = .ready(latest: Self.appleHealthRow(17.9), samples: [Self.appleHealthRow(17.9)])
        store.seedSummaryForTesting(Self.summary(bmi: 18.4))
        #expect(store.metricStates[.bmi]?.latestMeasurement?.primaryValue == 18.4, "The summary landing moves the tile.")

        await store.refreshMetricStates(kinds: [.bmi], measurementsRepo: measurementsRepo, rangeDays: 30, now: Self.now)
        #expect(store.metricStates[.bmi]?.latestMeasurement?.primaryValue == 18.4)

        // An SWR revalidation after the pass: the tile follows it.
        store.seedSummaryForTesting(Self.summary(bmi: 18.5))
        #expect(store.metricStates[.bmi]?.latestMeasurement?.primaryValue == 18.5)

        // A summary without the card (height removed): empty, past the sticky rule.
        store.seedSummaryForTesting(Self.summary(bmi: nil))
        #expect(store.metricStates[.bmi] == .empty(reason: .noData))
    }

    @Test("bmiTileState: no card or no value is empty, a card without a date carries no recency")
    func bmiTileStateEdges() {
        #expect(DashboardStore.bmiTileState(card: nil) == .empty(reason: .noData))
        #expect(DashboardStore.bmiTileState(card: Self.summary(bmi: .nan).metrics.first) == .empty(reason: .noData))
        let undated = DashboardStore.bmiTileState(card: Self.summary(bmi: 18.4, updatedAt: nil).metrics.first, now: Self.now)
        #expect(undated.latestMeasurement?.recordedAt == Self.now)
        #expect(undated.latestMeasurement?.kind == .bmi)
    }
}

/// Thread-safe request log for the URL stub.
private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    func append(_ url: String) {
        lock.withLock { storage.append(url) }
    }

    var urls: [String] {
        lock.withLock { storage }
    }
}

// swiftlint:enable force_unwrapping
