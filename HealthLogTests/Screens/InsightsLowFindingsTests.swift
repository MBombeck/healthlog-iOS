import Foundation
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// The low findings of bughunt 6 (N1 to N17) that live in the app, one test
/// each. N1 and N2 are covered in `DailyBriefingReadTests`, N13 in
/// `CoachReasoningTests`.
@Suite("Bughunt 6: low findings in the app", .serialized, .mockURLSession)
@MainActor
struct InsightsLowFindingsTests {
    // MARK: - N4

    @Test("N4: the appointment item opens its named visit and has a glyph")
    func upcomingVisitOpensItsVisit() {
        #expect(TodayHeroActionRoute.resolve(intent: "checkup.view", href: "/checkups?visit=enc_1") == .visit(id: "enc_1"))
        #expect(TodayHeroActionRoute.resolve(intent: "checkup.view", href: nil) == .checkupFrontDoor)
        #expect(PriorityRailCard.symbol(for: DailyPriorityItem.Kind(rawValue: "upcoming_visit")) != nil)
    }

    // MARK: - N5

    @Test("N5: a null score while the rollups warm says so, a warm null still says no data")
    func healthScoreWarmingIsNotNoData() async {
        let warm = Mutex(false)
        MockURLProtocol.install { req in
            let extras = warm.withLock { $0 } ? "{}" : "null"
            let body = #"{"data":{"healthScore":null,"extras":\#(extras),"briefingState":"ready"}}"#
            return Self.ok(req, body)
        }
        let repo = AnalyticsRepository(api: Self.makeAPI())
        do {
            _ = try await repo.healthScore()
            Issue.record("expected a refusal")
        } catch let HLError.server(_, code, _) {
            #expect(code == "health_score_warming")
        } catch {
            Issue.record("unexpected \(error)")
        }
        warm.withLock { $0 = true }
        do {
            _ = try await repo.healthScore()
            Issue.record("expected a refusal")
        } catch let HLError.server(_, code, _) {
            #expect(code == "no_health_score")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    // MARK: - N6

    @Test("N6: the daily cache key rolls over at the account's midnight, not Berlin's")
    func dayKeyFollowsAccountZone() throws {
        let losAngeles = try #require(TimeZone(identifier: "America/Los_Angeles"))
        // 2026-06-03 02:00 Berlin, still 2026-06-02 17:00 in Los Angeles.
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-06-03T00:00:00Z"))
        #expect(BerlinDayKey.string(for: instant, timeZone: losAngeles) == "2026-06-02")
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        #expect(BerlinDayKey.string(for: instant, timeZone: berlin) == "2026-06-03")
    }

    // MARK: - N7

    @Test("N7: the chip tone is the server's classification colour, not the last day's band")
    func chipToneFromClassification() {
        #expect(InsightsMetricStatusDescriptor.classificationTone(color: "var(--info)") == .neutral)
        #expect(InsightsMetricStatusDescriptor.classificationTone(color: "var(--success)") == .success)
        #expect(InsightsMetricStatusDescriptor.classificationTone(color: "var(--warning)") == .warning)
        // R20: never the alarm tone on this card.
        #expect(InsightsMetricStatusDescriptor.classificationTone(color: "var(--destructive)") == .warning)
        #expect(InsightsMetricStatusDescriptor.classificationTone(color: "teal") == .neutral)
    }

    // MARK: - N8

    @Test("N8: a level shift names a date and its levels, never the raw key")
    func shiftReadsAsDateWithLevels() {
        let shift = InsightsHealthStatusDTO.Shift(
            metric: "RESTING_HEART_RATE", breakDate: "2026-11-12", beforeMean: 58, afterMean: 64.5, direction: "up"
        )
        let line = InsightsHealthStatusCard.shiftSubline(shift)
        #expect(!line.contains("2026-11-12"))
        #expect(line.contains(HLValueFormat.number(58, fractionDigits: 0 ... 1)))
        #expect(line.contains(HLValueFormat.number(64.5, fractionDigits: 0 ... 1)))
    }

    @Test("N8: an active illness explains the signals instead of listing possible factors")
    func illnessExplainsSignals() throws {
        let value = try JSONDecoder.hlDefault.decode(
            DerivedMetricDTO.Value.self,
            from: Data(#"{"fired":true,"illnessExplained":true}"#.utf8)
        )
        #expect(value.illnessExplained == true)
        let explained = WellnessScorePresentation.DeviationSummary(
            fired: true, contributing: ["RESTING_HEART_RATE"], checked: 2, illnessExplained: true
        )
        #expect(WellnessScorePresentation.factorsText(explained)
            == String(localized: "insights.derived.coincident.illnessExplained"))
        let open = WellnessScorePresentation.DeviationSummary(fired: true, contributing: ["RESTING_HEART_RATE"], checked: 2)
        #expect(WellnessScorePresentation.factorsText(open)
            != String(localized: "insights.derived.coincident.illnessExplained"))
        #expect(WellnessScorePresentation.factorsText(open)?.contains(MetricKind.restingHeartRate.displayName) == true)
        let unnamed = WellnessScorePresentation.DeviationSummary(
            fired: true, contributing: ["RESTING_HEART_RATE", "SOME_FUTURE_VITAL"], checked: 2
        )
        #expect(WellnessScorePresentation.factorsText(unnamed) == WellnessScorePresentation.factorsText(open), "no raw word")
        let onlyUnnamed = WellnessScorePresentation.DeviationSummary(fired: true, contributing: ["SOME_FUTURE_VITAL"], checked: 1)
        #expect(WellnessScorePresentation.factorsText(onlyUnnamed) == nil)
    }

    // MARK: - N9

    @Test("N9: one unreadable derived metric drops alone, the grid keeps the rest")
    func derivedBatchIsLossy() throws {
        let json = Data(#"""
        {"metrics":{
          "READINESS":{"metric":"READINESS","status":"ok","value":{"score":72},
            "coverage":{"requiredInputs":3,"presentInputs":3,"historyDays":14,"missing":[]},
            "provenance":{"inputs":["HRV"],"source":"rollup","windowDays":28,"computedAt":"2026-11-25T06:00:00.000Z"}},
          "BROKEN":{"metric":"BROKEN"}
        }}
        """#.utf8)
        let batch = try JSONDecoder.hlDefault.decode(DerivedBatchResponse.self, from: json)
        #expect(batch.metrics["BROKEN"] == nil)
        #expect(batch.metrics["READINESS"]?.value?.score == 72, "the readable metric stays")
    }

    // MARK: - N10

    @Test("N10: a failed correlations read is a failure with a retry, a gated one stays quiet")
    func correlationsFailureIsSaid() async {
        // A body the client cannot read: a failure without transport retries.
        let status = Mutex(0)
        MockURLProtocol.install { req in
            switch status.withLock({ $0 }) {
            case 200: Self.ok(req, #"{"data":{"discovered":[],"pairsTested":4,"fdrQ":0.1,"minPairs":20}}"#)
            case 404: Self.ok(req, #"{"data":null,"error":"gone"}"#, status: 404)
            default: Self.ok(req, #"{"data":{"discovered":"broken"}}"#)
            }
        }
        let store = CorrelationsDiscoveryStore(
            repo: CorrelationsDiscoveryRepository(api: Self.makeAPI()),
            patterns: PatternsRepository(api: Self.makeAPI())
        )
        await store.load()
        #expect(store.loadFailed)
        status.withLock { $0 = 404 }
        await store.refresh()
        #expect(!store.loadFailed, "a gated surface is not a failure")
        status.withLock { $0 = 200 }
        await store.refresh()
        #expect(!store.loadFailed)
    }

    @Test("N10: a failed mood relations read is said, the module switched off is not")
    func moodRelationsFailureIsSaid() async {
        // A cut-off body: the relations decode reads a mistyped slice as
        // empty, so only an unreadable answer is a failed read.
        MockURLProtocol.install { req in Self.ok(req, #"{"data":{"tagInfluence":"#) }
        let store = MoodRelationsStore(repo: MoodRelationsRepository(api: Self.makeAPI()))
        await store.load()
        #expect(store.loadFailed)
        #expect(!store.hasContent)
    }

    // MARK: - N11

    @Test("N11: a factor relationship marked not relevant is not shown")
    func dismissedCrosstabRowsStayOut() async {
        MockURLProtocol.install { req in
            Self.ok(req, #"""
            {"data":{"factorCrosstab":[
              {"factor":"stress","labelKey":"mood.factor.stress","categoryKey":"factors","inverse":false,
               "metricKey":"sleep","display":"hours","mode":"mean","lowDays":10,"highDays":10,"lowAvg":7,
               "highAvg":6,"delta":-1,"pValue":0.01,"qValue":0.02,"confidence":"medium","dismissed":true},
              {"factor":"energy","labelKey":"mood.factor.energy","categoryKey":"factors","inverse":false,
               "metricKey":"steps","display":"count","mode":"mean","lowDays":10,"highDays":10,"lowAvg":5000,
               "highAvg":7000,"delta":2000,"pValue":0.01,"qValue":0.03,"confidence":"medium"}
            ]}}
            """#)
        }
        let store = MoodRelationsStore(repo: MoodRelationsRepository(api: Self.makeAPI()))
        await store.load()
        #expect(store.factorCrosstab.map(\.factor) == ["energy"])
    }

    // MARK: - N12

    @Test("N12: dose change, vaccination, procedure and lab values are worded, never an empty row")
    func visitPreparationKindsAreWorded() {
        for kind in ["doseChange", "vaccination", "procedure", "labResult"] {
            let named = NotableWording.app.change(
                DayNotableWindow.Change(date: "2026-10-01", kind: kind, id: "x", title: "Lisinopril")
            )
            #expect(named != "Lisinopril", "\(kind) reads as more than a bare name")
            #expect(named.contains("Lisinopril"))
            let unnamed = NotableWording.app.change(
                DayNotableWindow.Change(date: "2026-10-01", kind: kind, id: "x", title: "")
            )
            #expect(!unnamed.trimmingCharacters(in: .whitespaces).isEmpty, "\(kind) without a name is not an empty row")
        }
    }

    // MARK: - N14

    @Test("N14: an aborted turn is no bubble, and Markdown reads as text")
    func coachHistoryDropsAbortMarkersAndRendersMarkdown() throws {
        let detail = try JSONDecoder.hlDefault.decode(CoachConversationDetailDTO.self, from: Data(#"""
        {"id":"c1","title":"Schlaf","createdAt":"","updatedAt":"","messages":[
          {"id":"m1","role":"user","content":"Wie schlafe ich?","createdAt":""},
          {"id":"m2","role":"assistant","content":"  ","createdAt":""},
          {"id":"m3","role":"assistant","content":"Du schläfst **gut**.","createdAt":""}
        ],"summary":null}
        """#.utf8))
        #expect(detail.messages.map(\.id) == ["m1", "m3"])
        let rendered = String(HLInsightProse.attributed(detail.messages[1].content).characters)
        #expect(rendered == "Du schläfst gut.")
    }

    // MARK: - N16

    @Test("N16: a failing background fetch and the server's credit lines reach the overview")
    func environmentReadsFailureAndCredits() throws {
        let overview = try JSONDecoder.hlDefault.decode(EnvironmentOverviewDTO.self, from: Data(#"""
        {"home":null,"travel":[],"context":{"days":12,"latestDate":"2026-11-20","latestFetchedAt":null},
         "lastFetchFailure":{"lastFailedAt":"2026-11-24T05:00:00.000Z","failures":3},
         "attribution":"Weather data by Open-Meteo.com",
         "attributions":["Weather data by Open-Meteo.com","Air quality: CAMS European air quality forecasts"]}
        """#.utf8))
        let failure = try #require(overview.lastFetchFailure)
        #expect(failure.failures == 3)
        #expect(!EnvironmentScreen.fetchFailureText(failure).isEmpty)
        #expect(overview.attributions.count == 2)
        let credit = EnvironmentAttributionView.credit(for: overview.attributions.joined(separator: "\n"))
        #expect(credit.contains("CAMS"))
    }

    // MARK: - Helpers

    nonisolated static func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    nonisolated static func ok(_ req: URLRequest, _ body: String, status: Int = 200) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }
}
