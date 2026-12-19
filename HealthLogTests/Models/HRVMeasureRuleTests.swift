import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **One HRV measure for every surface (#233, HealthLog#2013).**
///
/// The server's rule: with any RMSSD reading (`HRV_RMSSD`) RMSSD is the HRV,
/// SDNN (`HEART_RATE_VARIABILITY`) only without, never the two in one figure,
/// SDNN keeps its own chart. The app applies it to the summaries slice's
/// counts (all time) because the server does not send its decision.
@Suite("HRV measure rule — RMSSD first, SDNN only without (#2013)", .serialized, .mockURLSession)
struct HRVMeasureRuleTests {
    private static func summaries(sdnn: Int?, rmssd: Int?) -> [String: MeasurementAvailabilityDTO.CountSummary] {
        var out: [String: MeasurementAvailabilityDTO.CountSummary] = [:]
        if let sdnn { out["HEART_RATE_VARIABILITY"] = .init(count: sdnn, latest: 44, mean: 45, avg30: nil) }
        if let rmssd { out["HRV_RMSSD"] = .init(count: rmssd, latest: 55, mean: 54, avg30: nil) }
        return out
    }

    private static func family(sdnn: Int?, rmssd: Int?) -> RecoveryInsightsDTO {
        RecoveryInsightsRepository.buildFamily(from: summaries(sdnn: sdnn, rmssd: rmssd))
    }

    // MARK: - The rule

    @Test("only SDNN gives SDNN")
    func onlySDNN() {
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: 400, rmssd: nil)) == .hrv)
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: 400, rmssd: 0)) == .hrv)
    }

    @Test("only RMSSD gives RMSSD")
    func onlyRMSSD() {
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: nil, rmssd: 30)) == .hrvRMSSD)
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: 0, rmssd: 30)) == .hrvRMSSD)
    }

    @Test("both give RMSSD, however many SDNN readings there are")
    func bothGiveRMSSD() {
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: 4000, rmssd: 1)) == .hrvRMSSD)
    }

    @Test("neither gives nothing")
    func neither() {
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: nil, rmssd: nil)) == nil)
    }

    @Test("recovery off: RMSSD counts only without any SDNN, as on the server")
    func blockedRMSSD() {
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: 400, rmssd: 30), blocked: [.hrvRMSSD]) == .hrv)
        #expect(HRVMeasureRule.primary(in: Self.summaries(sdnn: nil, rmssd: 30), blocked: [.hrvRMSSD]) == .hrvRMSSD)
    }

    @Test("historical RMSSD only, currently only SDNN: RMSSD, as on the server")
    func historicalRMSSDStillLeads() {
        // RMSSD stopped long ago (no 30-day mean), SDNN arrives every night.
        let summaries: [String: MeasurementAvailabilityDTO.CountSummary] = [
            "HRV_RMSSD": .init(count: 12, latest: 58, mean: 57, avg30: nil),
            "HEART_RATE_VARIABILITY": .init(count: 400, latest: 44, mean: 45, avg30: 46)
        ]
        #expect(HRVMeasureRule.primary(in: summaries) == .hrvRMSSD)
        #expect(RecoveryInsightsRepository.buildFamily(from: summaries).hrvMeasure() == .hrvRMSSD)
    }

    // MARK: - The server's decision (#233, server 1.51.0)

    private static func slice(_ hrvMeasure: String?) throws -> MeasurementAvailabilityDTO {
        let field = hrvMeasure.map { ",\"hrvMeasure\":\($0)" } ?? ""
        let json = #"{"summaries":{"HRV_RMSSD":{"count":30},"HEART_RATE_VARIABILITY":{"count":400}},"recoveryEmpty":null"#
            + field + "}"
        return try JSONDecoder().decode(MeasurementAvailabilityDTO.self, from: Data(json.utf8))
    }

    private static func family(from slice: MeasurementAvailabilityDTO) -> RecoveryInsightsDTO {
        RecoveryInsightsRepository.buildFamily(
            from: slice.summaries,
            recoveryEmpty: slice.recoveryEmpty,
            serverHRVMeasure: slice.reportsHRVMeasure ? .some(slice.hrvMeasure) : nil
        )
    }

    @Test("the server's hrvMeasure is read when present and wins over the local rule")
    func serverFieldWins() throws {
        // The counts alone say RMSSD; the server resolved SDNN (recovery off).
        let sdnn = try Self.slice(#""HEART_RATE_VARIABILITY""#)
        #expect(sdnn.reportsHRVMeasure)
        #expect(Self.family(from: sdnn).hrvMeasure() == .hrv)
        let rmssd = try Self.slice(#""HRV_RMSSD""#)
        #expect(Self.family(from: rmssd).hrvMeasure(blocked: [.hrvRMSSD]) == .hrvRMSSD, "already resolved")
        let none = try Self.slice("null")
        #expect(none.reportsHRVMeasure)
        #expect(Self.family(from: none).hrvMeasure() == nil)
    }

    @Test("without the field, or with a name this build does not know, the local rule decides")
    func serverFieldMissing() throws {
        let missing = try Self.slice(nil)
        #expect(!missing.reportsHRVMeasure)
        #expect(Self.family(from: missing).hrvMeasure() == .hrvRMSSD)
        let unknown = try Self.slice(#""HRV_SOMETHING_NEW""#)
        #expect(!unknown.reportsHRVMeasure)
        #expect(Self.family(from: unknown).hrvMeasure() == .hrvRMSSD)
    }

    @Test("a cached slice and a cached family keep the server's decision, null included")
    func serverFieldSurvivesTheCache() throws {
        for wire in [#""HEART_RATE_VARIABILITY""#, "null", nil] {
            let slice = try Self.slice(wire)
            let cached = try JSONDecoder().decode(MeasurementAvailabilityDTO.self, from: JSONEncoder().encode(slice))
            #expect(cached.reportsHRVMeasure == slice.reportsHRVMeasure, "\(String(describing: wire))")
            #expect(cached.hrvMeasure == slice.hrvMeasure)
            let family = Self.family(from: slice)
            let cachedFamily = try JSONDecoder().decode(RecoveryInsightsDTO.self, from: JSONEncoder().encode(family))
            #expect(cachedFamily == family)
            #expect(cachedFamily.hrvMeasure() == family.hrvMeasure())
        }
    }

    // MARK: - The HRV page

    @MainActor
    @Test("both: the HRV page shows RMSSD and SDNN keeps a page of its own")
    func bothKeepSDNNApart() {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: unusedAPI()))
        store.seedFamilyForTesting(Self.family(sdnn: 400, rmssd: 30))
        let shown = store.displayKind(for: .hrv)
        #expect(shown == .hrvRMSSD)
        #expect(store.otherHRVMeasure(besides: shown) == .hrv)
        // Only RMSSD: no SDNN row. Only SDNN: the page is SDNN, no row either.
        store.seedFamilyForTesting(Self.family(sdnn: nil, rmssd: 30))
        #expect(store.otherHRVMeasure(besides: store.displayKind(for: .hrv)) == nil)
        store.seedFamilyForTesting(Self.family(sdnn: 400, rmssd: nil))
        #expect(store.displayKind(for: .hrv) == .hrv)
        #expect(store.otherHRVMeasure(besides: .hrv) == nil)
    }

    @MainActor
    @Test("the page's sources and values open the measure shown")
    func sourcesFollowTheMeasure() {
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: unusedAPI()))
        store.seedFamilyForTesting(Self.family(sdnn: 400, rmssd: 30))
        let rmssd = InsightsMetricInfo.content(for: store.displayKind(for: .hrv), showsCorrelation: false)
        #expect(rmssd.topic == .metric(.hrvRMSSD))
        #expect(rmssd.title == MetricKind.hrvRMSSD.displayName)
        store.seedFamilyForTesting(Self.family(sdnn: 400, rmssd: nil))
        let sdnn = InsightsMetricInfo.content(for: store.displayKind(for: .hrv), showsCorrelation: false)
        #expect(sdnn.topic == .metric(.hrv))
    }

    @Test("the usual range reads the measure shown")
    func usualRangeFollowsTheMeasure() {
        #expect(CoachReadRepository.metric(for: .hrvRMSSD) == "HRV_RMSSD")
        #expect(CoachReadRepository.metric(for: .hrv) == "HEART_RATE_VARIABILITY")
    }

    @Test("the RMSSD page reads the HRV assessment only from a server that writes it about RMSSD")
    func assessmentNeedsTheServerRule() throws {
        let suite = "HRVMeasureRuleTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Unknown and older servers write it about SDNN: no assessment.
        #expect(MetricInsightsRepository.statusRequest(for: .hrvRMSSD, locale: "de", defaults: defaults) == nil)
        defaults.set("1.50.0", forKey: KnownServerVersion.defaultsKey)
        #expect(MetricInsightsRepository.statusRequest(for: .hrvRMSSD, locale: "de", defaults: defaults) == nil)

        defaults.set("1.50.1", forKey: KnownServerVersion.defaultsKey)
        let request = try #require(MetricInsightsRepository.statusRequest(for: .hrvRMSSD, locale: "de", defaults: defaults))
        #expect(request.path == "/api/insights/metric-status")
        #expect(request.query.first { $0.0 == "metric" }?.1 == "HEART_RATE_VARIABILITY")
    }

    // MARK: - Update path

    @Test("a value cached before #2013 decodes and never shows the wrong measure")
    func legacyValueDecodes() throws {
        let decoder = JSONDecoder()
        // The old field said RMSSD: RMSSD has readings, nothing known about SDNN.
        let rmssd = try decoder.decode(RecoveryInsightsDTO.self, from: Data(#"{"items":[],"hrvShowsRMSSD":true}"#.utf8))
        #expect(rmssd.hrvMeasure() == .hrvRMSSD)
        // The old field said SDNN, or is missing altogether: the page stays on SDNN.
        let sdnn = try decoder.decode(RecoveryInsightsDTO.self, from: Data(#"{"items":[],"hrvShowsRMSSD":false}"#.utf8))
        #expect(sdnn.hrvMeasuresWithReadings.isEmpty)
        #expect(sdnn.hrvMeasure() == nil)
        let bare = try decoder.decode(RecoveryInsightsDTO.self, from: Data(#"{"items":[],"emptyReason":"general"}"#.utf8))
        #expect(bare.emptyReason == "general")
        #expect(bare.hrvMeasure() == nil)
    }

    @MainActor
    @Test("a value cached before #2013 puts SDNN on the page, never an empty RMSSD one")
    func legacyValueRendersSDNN() throws {
        let legacy = try JSONDecoder().decode(RecoveryInsightsDTO.self, from: Data(#"{"items":[],"hrvShowsRMSSD":false}"#.utf8))
        let store = RecoveryInsightsStore(repo: RecoveryInsightsRepository(api: unusedAPI()))
        store.seedFamilyForTesting(legacy)
        #expect(store.displayKind(for: .hrv) == .hrv)
        #expect(store.otherHRVMeasure(besides: .hrv) == nil)
    }

    @Test("a value written now round-trips its measures and drops an unknown one")
    func roundTrip() throws {
        let value = Self.family(sdnn: 400, rmssd: 30)
        let decoded = try JSONDecoder().decode(RecoveryInsightsDTO.self, from: JSONEncoder().encode(value))
        #expect(decoded == value)
        let unknown = try JSONDecoder().decode(
            RecoveryInsightsDTO.self,
            from: Data(#"{"items":[],"hrvMeasuresWithReadings":["somethingNew","heartRateVariability"]}"#.utf8)
        )
        #expect(unknown.hrvMeasuresWithReadings == [.hrv])
    }

    // MARK: - Today and the vitals row

    private static func metric(_ kind: MetricKind, latest: Double?) -> DashboardMetric {
        DashboardMetric(
            id: kind.rawValue,
            kind: kind,
            title: kind.rawValue,
            latestValue: latest,
            secondaryValue: nil,
            unit: "ms",
            trend: .flat,
            sparkline: [],
            updatedAt: nil
        )
    }

    @Test("the Today HRV slot shows RMSSD in its own row and never a second RMSSD tile")
    func todaySlot() {
        let metrics = [Self.metric(.weight, latest: 72), Self.metric(.hrv, latest: 44), Self.metric(.hrvRMSSD, latest: 55)]
        let rmssd = DashboardPulseTileSource.slots(for: metrics, digest: nil, pulseTileVisible: true, hrvMeasure: .hrvRMSSD)
        #expect(rmssd.map(\.layoutKind) == [.weight, .hrv])
        #expect(rmssd.map(\.metric.kind) == [.weight, .hrvRMSSD])
        let sdnn = DashboardPulseTileSource.slots(for: metrics, digest: nil, pulseTileVisible: true, hrvMeasure: .hrv)
        #expect(sdnn.map(\.layoutKind) == [.weight, .hrv])
        #expect(sdnn.map(\.metric.kind) == [.weight, .hrv])
    }

    @Test("a visible HRV tile also needs the RMSSD tile its slot may show")
    func todayRows() {
        let layout = DashboardWidgetLayout(widgets: [
            DashboardWidgetConfig(id: DashboardWidgetId.hrv, visible: false, tileVisible: true, order: 3)
        ])
        let rows = DashboardPulseTileSource.tileRows(in: layout)
        #expect(rows.map(\.kind) == [.hrv, .hrvRMSSD])
        let hidden = DashboardWidgetLayout(widgets: [
            DashboardWidgetConfig(id: DashboardWidgetId.hrv, visible: false, tileVisible: false, order: 3)
        ])
        #expect(DashboardPulseTileSource.tileRows(in: hidden).isEmpty)
    }

    @Test("Today takes the measure from the family, else from the RMSSD read")
    func todayMeasure() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = HealthLog.Measurement(id: "r", kind: .hrvRMSSD, recordedAt: at, value: .scalar(55))
        #expect(DashboardHRVTileSource.measure(family: Self.family(sdnn: 400, rmssd: 30), rmssdState: nil) == .hrvRMSSD)
        #expect(DashboardHRVTileSource.measure(family: Self.family(sdnn: 400, rmssd: nil), rmssdState: nil) == .hrv)
        #expect(DashboardHRVTileSource.measure(family: nil, rmssdState: .ready(latest: reading, samples: [reading])) == .hrvRMSSD)
        // Older RMSSD readings still make RMSSD the measure: any reading counts.
        #expect(DashboardHRVTileSource.measure(family: nil, rmssdState: .empty(reason: .outsideRange(latestAt: at))) == .hrvRMSSD)
        #expect(DashboardHRVTileSource.measure(family: nil, rmssdState: .empty(reason: .noData)) == .hrv)
        #expect(DashboardHRVTileSource.measure(family: nil, rmssdState: .loading) == .hrv)
        // Recovery switched off: SDNN, as on the server.
        #expect(DashboardHRVTileSource.measure(
            family: Self.family(sdnn: 400, rmssd: 30), rmssdState: nil, blocked: [.hrvRMSSD]
        ) == .hrv)
    }

    @Test("the vitals HRV row reads the account's measure and still opens the HRV page")
    func vitalsRow() {
        let metrics = [Self.metric(.hrv, latest: 44), Self.metric(.hrvRMSSD, latest: 55)]
        let rmssd = InsightsVitalsDashboard.tiles(from: metrics, hrvMeasure: .hrvRMSSD)
        #expect(rmssd.count == 1)
        #expect(rmssd.first?.kind == .hrv)
        #expect(rmssd.first?.displayValue == 55)
        #expect(rmssd.first?.shortTitle == MetricKind.hrvRMSSD.shortDisplayName)
        let sdnn = InsightsVitalsDashboard.tiles(from: metrics, hrvMeasure: .hrv)
        #expect(sdnn.first?.displayValue == 44)
        // RMSSD is the measure but has no value: the row stays away, it never
        // shows SDNN in its place.
        let missing = InsightsVitalsDashboard.tiles(from: [Self.metric(.hrv, latest: 44)], hrvMeasure: .hrvRMSSD)
        #expect(missing.isEmpty)
    }
}

/// A client that is never asked: the tests seed the family directly.
private func unusedAPI() -> APIClient {
    let env = AppEnvironment(
        baseURL: URL(string: "https://test.healthlog.local")!,
        bundleID: "dev.healthlog.app",
        appVersion: "1.7.0",
        buildNumber: "1"
    )
    return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
}
