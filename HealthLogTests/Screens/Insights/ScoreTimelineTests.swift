import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// **The score page "Verlauf"** (concept C, feature `insights.score-detail-v2`,
/// contract #203 of 29 Nov 2026).
///
/// `detail` on the single derived route as the contract has it (and with
/// fields of the wrong shape), the day picker and the day's parts, the 7 and
/// 30 day windows, the picked bar, where a part's row leads, the readings in
/// their unit tokens, "Berechnung" from `method`, the health score's pillars,
/// stress and strain without parts, the withheld pillar, "Alle Werte", and
/// that without the key the page stays as it was.
@Suite("Score page Verlauf (insights.score-detail-v2)", .serialized)
struct ScoreTimelineTests {
    // MARK: - Wire

    /// The shape of `ScoreDetail` in the server's `docs/api/openapi.yaml`.
    static func detailJSON(
        metric: String = "READINESS",
        day: String = "2026-11-29",
        score: String = "88",
        band: String = #""green""#,
        withheld: String = "[]",
        components: String? = nil,
        criteria: String? = nil
    ) -> String {
        let parts = components ?? #"""
        [{"key":"rhr","value":100,"weight":0.25,"observed":{"value":54,"unit":"bpm","asOf":"2026-11-29","label":null},"usual":{"value":58},"valuesRoute":"/insights/resting-pulse"},
         {"key":"sleep","value":79,"weight":0.2,"observed":{"value":79,"unit":"score","asOf":"2026-11-29","label":null},"usual":{"value":75},"valuesRoute":null},
         {"key":"mood","value":44.6,"weight":0.15,"observed":null,"usual":null,"valuesRoute":null}]
        """#
        let bands = criteria ?? #"""
        [{"range":{"min":70,"max":100},"band":"green"},{"range":{"min":50,"max":69},"band":"yellow"},{"range":{"min":0,"max":49},"band":"red"}]
        """#
        let days = (1 ... 29).map { #"{"day":"2026-11-\#(String(format: "%02d", $0))","value":\#(70 + $0 % 10)}"# }.joined(separator: ",")
        return #"""
        {"metric":"\#(metric)","day":"\#(day)","today":"2026-11-29","score":\#(score),"band":\#(band),
         "coverage":{"present":3,"required":5},"comparison":{"mean30":80},"withheld":\#(withheld),
         "components":\#(parts),"days":[\#(days)],
         "method":{"origin":"computed",
           "inputs":[{"key":"rhr","weight":0.25,"window":{"unit":"night","count":1,"against":30}},
                     {"key":"mood","weight":0.15,"window":{"unit":"day","count":7,"against":null}},
                     {"key":"sleep","weight":null,"window":{"unit":"night","count":1,"against":null}}],
           "criteria":\#(bands),
           "minimum":{"count":2,"of":5},"standard":{"name":"HealthLog 1.50","url":"https://healthlog.dev/scores"}}}
        """#
    }

    static func detail(_ json: String = detailJSON()) throws -> ScoreDetail {
        try JSONDecoder.hlDefault.decode(ScoreDetail.self, from: Data(json.utf8))
    }

    @Test("the page decodes as the contract has it")
    func decodesTheContract() throws {
        let detail = try Self.detail()
        #expect(detail.day == "2026-11-29" && detail.today == "2026-11-29")
        #expect(detail.score == 88 && detail.band == "green")
        #expect(detail.present == 3 && detail.required == 5)
        #expect(detail.mean30 == 80)
        #expect(detail.withheld.isEmpty)
        #expect(detail.days.count == 29)
        let rhr = try #require(detail.components.first)
        #expect(rhr.observed == ScoreDetail.Observed(value: 54, unit: "bpm", asOf: "2026-11-29"))
        #expect(rhr.usual == 58)
        #expect(rhr.valuesRoute == "/insights/resting-pulse")
        #expect(detail.method.origin == "computed")
        #expect(detail.method.inputs.first?.window == ScoreMethod.Window(unit: "night", count: 1, against: 30))
        #expect(detail.method.criteria.first == ScoreMethod.Criterion(min: 70, max: 100, band: "green"))
        #expect(detail.method.minimum == ScoreMethod.Minimum(count: 2, of: 5))
        #expect(detail.method.standard?.name == "HealthLog 1.50")
    }

    @Test("the single route's envelope reads only detail; a metric without one has none")
    func envelope() throws {
        let with = try JSONDecoder.hlDefault.decode(
            ScoreDetailEnvelope.self, from: Data(#"{"metric":"READINESS","status":"ok","detail":\#(Self.detailJSON())}"#.utf8)
        )
        #expect(with.detail?.score == 88)
        let none = try JSONDecoder.hlDefault.decode(
            ScoreDetailEnvelope.self,
            from: Data(#"{"metric":"RECOVERY_SCORE","detail":null}"#.utf8)
        )
        #expect(none.detail == nil)
    }

    @Test("a field of the wrong shape costs that field, never the page")
    func malformed() throws {
        let detail = try Self.detail(#"""
        {"day":"2026-11-29","today":"2026-11-29","score":"88","band":7,"coverage":"5","comparison":[],
         "withheld":{"a":1},"components":[{"key":"rhr","value":"x","observed":"54 bpm","usual":[58]},{"value":3}],
         "days":[{"day":"2026-11-28","value":70},{"day":3}],
         "method":{"origin":1,"inputs":[{"key":"rhr","window":"night"}],"criteria":[{"range":"70 bis 100","band":"green"},{"range":{"min":0,"max":49},"band":"red"}],"minimum":"2","standard":"x"}}
        """#)
        #expect(detail.score == nil && detail.band == nil)
        #expect(detail.required == 0 && detail.mean30 == nil && detail.withheld.isEmpty)
        #expect(detail.components.map(\.key) == ["rhr"])
        #expect(detail.components.first?.observed == ScoreDetail.Observed(value: nil, unit: nil))
        #expect(detail.components.first?.usual == nil)
        #expect(detail.days.map(\.day) == ["2026-11-28"])
        #expect(detail.method.inputs.first?.window == nil)
        #expect(detail.method.criteria == [ScoreMethod.Criterion(min: 0, max: 49, band: "red")])
        #expect(detail.method.minimum == nil && detail.method.standard == nil)
    }

    // MARK: - Without the key, the page that was

    @Test("without the key every score keeps its page; with it the five scores of the contract change, recovery stays")
    func keyGatesThePage() {
        for metric in ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"] {
            #expect(!ScoreTimelineModel.serves(metric, contract: false))
        }
        for metric in ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "STRESS_SCORE", "STRAIN_SCORE"] {
            #expect(ScoreTimelineModel.serves(metric, contract: true))
        }
        #expect(!ScoreTimelineModel.serves("RECOVERY_SCORE", contract: true))
        #expect(!ServerFeatureKeys.isOpen(.scoreDetailV2, in: "insights.score-origin"))
        #expect(ServerFeatureKeys.isOpen(.scoreDetailV2, in: "insights.score-origin\ninsights.score-detail-v2"))
    }

    @Test("the sheets switch on the key and keep the old page in the other branch")
    func sheetsKeepTheOldPage() throws {
        for file in ["Sub/WellnessScoreDetailSheet.swift", "Sub/InsightsHealthScoreSheet.swift"] {
            let source = try Self.source(file)
            #expect(source.contains("ServerFeatureKeys.isOpen(.scoreDetailV2"), "\(file) does not read the key")
            #expect(source.contains("ScoreDetailPage("), "\(file) lost the page without the key")
            #expect(source.contains("ScoreTimelineHost("), "\(file) does not open the page Verlauf")
            #expect(source.contains("size: showsTimeline ? .wide(height: pageHeight) : .standard"), "\(file) changed the old sheet size")
        }
    }

    @Test("the page shows no assessment and no prose: the sheet reads the assessment only for the old page")
    func noAssessment() throws {
        let sheet = try Self.source("Sub/WellnessScoreDetailSheet.swift")
        #expect(sheet.contains("guard !showsTimeline"))
        let page = try Self.source("Sub/ScoreTimelinePage.swift")
        #expect(!page.contains("assessment"))
        #expect(!page.contains("HLInsightProse"))
    }

    @Test("the page opens full height on the phone and as a page sheet in a wide window, for its two columns")
    func wideSheet() {
        #expect(HLSheetSizing.resolve(.wide(height: 610), sizeClass: .compact) == .detents([.large]))
        #expect(HLSheetSizing.resolve(.wide(height: nil), sizeClass: .regular) == .page)
        // Once the page has measured itself the sheet is as tall as it.
        let measured = HLSheetSizing.resolve(.wide(height: 610), sizeClass: .regular)
        #expect(measured == .pageHeight(610))
        #expect(measured.detents(for: .wide(height: 610)) == [.height(610)])
        #expect(HLSheetSizing.resolve(.standard, sizeClass: .regular) == .formFitted)
    }

    // MARK: - Days

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    private static func model(
        _ answer: ScoreTimelineModel.DayAnswer,
        day: String = "2026-11-29",
        metric: String = "READINESS",
        frame: ScoreDetail? = nil
    ) throws -> ScoreTimelineModel {
        try .page(
            metric: metric,
            title: "Bereitschaft",
            selectedDay: day,
            answer: answer,
            frame: frame ?? detail(),
            fallbackToday: "2026-11-29",
            calendar: calendar
        )
    }

    @Test("the picker steps through the stored days and stops at both ends")
    func dayPicker() throws {
        let newest = try Self.model(.loading)
        #expect(newest.days.count == 29)
        #expect(newest.days.first == "2026-11-01" && newest.days.last == "2026-11-29")
        #expect(newest.canGoPrevious && !newest.canGoNext)
        #expect(newest.previousDay == "2026-11-28")
        let oldest = newest.picking("2026-11-01")
        #expect(!oldest.canGoPrevious && oldest.canGoNext)
        #expect(oldest.nextDay == "2026-11-02")
    }

    @Test("the day on screen: the picked one, else the newest page's, else today; no page is no parts")
    func hostDay() throws {
        let frame = try Self.detail(Self.detailJSON(day: "2026-11-27"))
        #expect(ScoreTimelineHostLogic.day(picked: nil, frame: frame, fallback: "x") == "2026-11-27")
        #expect(ScoreTimelineHostLogic.day(picked: "2026-11-12", frame: frame, fallback: "x") == "2026-11-12")
        #expect(ScoreTimelineHostLogic.day(picked: nil, frame: nil, fallback: "2026-11-29") == "2026-11-29")
        #expect(ScoreTimelineHostLogic.answer(nil) == .missing)
        #expect(ScoreTimelineHostLogic.answer(frame) == .loaded(frame))
    }

    @Test("a day asks the single route for its page, fresh; a day outside the window (422) is no page")
    func dayAsksForThePage() async throws {
        let query = DerivedMetricsRepository.query(metric: "READINESS", type: nil, day: "2026-11-28")
        #expect(query.map(\.0) == ["metric", "day"])
        #expect(DerivedMetricsRepository.query(metric: "READINESS", type: nil, day: nil).map(\.0) == ["metric"])

        let session = MockURLProtocolSession()
        defer { session.invalidate() }
        let seen = Seen()
        session.install { req in
            seen.record(req.url)
            let url = req.url ?? URL(fileURLWithPath: "/")
            let outside = url.query?.contains("day=2026-10-01") == true
            let body = outside
                ? Data(#"{"data":null,"error":{"code":"day_out_of_window","message":"x"}}"#.utf8)
                : Data(#"{"data":{"metric":"READINESS","status":"ok","detail":\#(Self.detailJSON(day: "2026-11-28"))},"error":null}"#.utf8)
            return (
                HTTPURLResponse(url: url, statusCode: outside ? 422 : 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse(),
                body
            )
        }
        let repo = DerivedMetricsRepository(api: Self.makeAPI(session: session))
        let page = try await repo.fetchDetail(metric: "READINESS", day: "2026-11-28")
        #expect(page?.day == "2026-11-28")
        let url = try #require(seen.urls.last)
        #expect(url.path == "/api/insights/derived")
        #expect(url.query?.contains("day=2026-11-28") == true)
        #expect(url.query?.contains("metric=READINESS") == true)
        #expect(try await repo.fetchDetail(metric: "READINESS", day: "2026-10-01") == nil)
    }

    @Test("the picked day's page fills ring, lines and parts; while it loads the stored number stands alone")
    func dayAnswerFillsThePage() throws {
        let loading = try Self.model(.loading, day: "2026-11-20")
        #expect(loading.factors.isEmpty && loading.factorsNote == nil)
        #expect(loading.score == 70)
        #expect(loading.tone == .neutral)

        let loaded = try Self.model(.loaded(Self.detail()))
        #expect(loaded.factors.map(\.id) == ["rhr", "sleep", "mood"])
        #expect(loaded.score == 88 && loaded.tone == .band(.good))
        #expect(loaded.coverage == String(localized: "insights.scoreDetail.coverage \(3) \(5)"))
        #expect(loaded.mean == String(localized: "30-day avg \("80")"))

        let missing = try Self.model(.missing, day: "2026-11-20")
        #expect(missing.factors.isEmpty)
        #expect(missing.factorsNote == String(localized: "insights.scoreDetail.noFactors"))
    }

    // MARK: - The parts

    @Test("a part reads the served reading against the served usual, in its unit token")
    func readingLines() {
        func line(_ value: Double, _ unit: String, usual: Double? = nil, key: String = "x", metric: String = "READINESS") -> String? {
            ScoreTimelineModel.readingLine(metric: metric, key: key, observed: .init(value: value, unit: unit), usual: usual)
        }
        #expect(line(54, "bpm", usual: 58) == String(localized: "insights.scoreDetail.reading \("54 bpm") \("58")"))
        #expect(line(54, "bpm") == "54 bpm")
        #expect(line(14.2, "breaths/min") == HLValueFormat.number(14.2, fractionDigits: 1 ... 1) + "/min")
        #expect(line(94, "%") == HLNumberFormat.percent(94))
        #expect(line(468, "min") == HLTimeFormat.duration(468 * 60))
        #expect(line(250, "clock") == HLTimeFormat.clock(minutesAfterMidnight: 250))
        #expect(line(74, "sd-min") == String(localized: "insights.scoreDetail.spreadMinutes \("74")"))
        #expect(line(79, "score", key: "sleep") == String(localized: "insights.scoreDetail.sleepScoreValue \("79")"))
        #expect(line(62, "score", key: "mood") == String(localized: "insights.scoreDetail.stabilityValue \("62")"))
        #expect(line(8432, "steps/day", key: "ACTIVITY", metric: "HEALTH_SCORE")
            == String(localized: "insights.scoreDetail.stepsPerDay \(HLValueFormat.number(8432, fractionDigits: 0 ... 0))"))
        // HbA1c keeps its decimal: 5.7 and 6.5 are the cut-offs, "6 %" is not
        // the reading. A share of time stays a whole percent (94 above).
        for value in [5.4, 5.7, 6.0, 6.5] {
            #expect(line(value, "%", key: "GLYCAEMIA", metric: "HEALTH_SCORE")
                == "HbA1c " + HLNumberFormat.percent(value, fractionDigits: 1))
        }
        #expect(line(5.7, "%", key: "GLYCAEMIA", metric: "HEALTH_SCORE") != line(6.0, "%", key: "GLYCAEMIA", metric: "HEALTH_SCORE"))
        // The server's label stands as sent; no reading, no line.
        let pair = ScoreTimelineModel.readingLine(
            metric: "HEALTH_SCORE", key: "BLOOD_PRESSURE", observed: .init(value: 128, unit: "mmHg", label: "128/82 mmHg"), usual: nil
        )
        #expect(pair == "128/82 mmHg")
        #expect(ScoreTimelineModel.readingLine(metric: "READINESS", key: "rhr", observed: nil, usual: 58) == nil)
    }

    @Test("a part's number takes its served band; its row reads its reading and leads to its values")
    func parts() throws {
        let model = try Self.model(.loaded(Self.detail()))
        let rhr = try #require(model.factors.first)
        #expect(rhr.valueText == "100" && rhr.band == .good)
        #expect(rhr.meta == String(localized: "insights.scoreDetail.reading \("54 bpm") \("58")"))
        #expect(rhr.target == .metric(.restingHeartRate))
        // 44.6 shows as 45 and reads in the band of 45.
        let mood = try #require(model.factors.last)
        #expect(mood.valueText == "45" && mood.band == .low && mood.meta == nil)
        #expect(mood.target == .mood)
        #expect(model.factors.allSatisfy { $0.symbol != nil })
    }

    @Test("a part's row leads to its metric: the server's route, else the app's own mapping; mood to its page")
    func rowTargets() {
        #expect(ScoreTimelineModel.target(key: "rhr", route: "/insights/resting-pulse", fallback: nil, canOpenMood: true)
            == .metric(.restingHeartRate))
        #expect(ScoreTimelineModel.target(key: "hrv", route: "/metrics/HEART_RATE_VARIABILITY", fallback: nil, canOpenMood: true)
            == .metric(.hrv))
        #expect(ScoreTimelineModel
            .target(key: "rhr", route: nil, fallback: .restingHeartRate, canOpenMood: true) == .metric(.restingHeartRate))
        #expect(ScoreTimelineModel.target(key: "timing", route: nil, fallback: nil, canOpenMood: true) == nil)
        #expect(ScoreTimelineModel.target(key: "mood", route: nil, fallback: nil, canOpenMood: false) == nil)
    }

    @Test("the page's heading is its own key, worded as on the web; the older page keeps its heading")
    func heading() {
        #expect(ScoreDetailModel.contributorsTitle == String(localized: "insights.scoreDetail.whatCounts"))
        #expect(ScoreDetailModel.contributorsTitle != "insights.scoreDetail.whatCounts")
    }

    // MARK: - Windows and the picked bar

    @Test("7 T shows the last week, 30 T the month; a picked day before the week moves the week to it")
    func windows() throws {
        let model = try Self.model(.loading)
        #expect(model.visibleBars(.month).count == 29)
        #expect(model.visibleBars(.week).map(\.day) == Array(model.bars.suffix(7)).map(\.day))
        let early = model.picking("2026-11-10")
        let week = early.visibleBars(.week)
        #expect(week.count == 7)
        #expect(week.last?.day == "2026-11-10")
        #expect(ScoreTimelineModel.Window.week.rawValue == 7 && ScoreTimelineModel.Window.month.rawValue == 30)
    }

    @Test("a tap on the chart picks the nearest stored day; the picked day is the one in full ink")
    func pickedBar() throws {
        let model = try Self.model(.loading, day: "2026-11-15")
        let bar = try #require(model.bars.first { $0.day == "2026-11-15" })
        #expect(model.selectedDay == bar.day)
        #expect(ScoreTimelineBars.day(nearest: bar.date.addingTimeInterval(3600 * 5), in: model.bars) == "2026-11-15")
        #expect(ScoreTimelineBars.day(nearest: bar.date.addingTimeInterval(-3600 * 20), in: model.bars) == "2026-11-14")
        #expect(ScoreTimelineBars.domain == 0 ... 100, "a bar's length is the score, so it starts at 0")
        #expect(ScoreTimelineBars.ticks == [50, 70, 100])
    }

    @Test("the period bar speaks the letters of every chart page, three months only on Alle Werte (#254)")
    func periodWords() {
        #expect(ScoreTimelineModel.Window.allCases.map(\.label) == [HLTimeRange.week.label, HLTimeRange.month.label])
        #expect(ScoreTimelineModel.Window.allCases.map(\.rangeAccessibilityLabel)
            == [HLTimeRange.week.rangeAccessibilityLabel, HLTimeRange.month.rangeAccessibilityLabel])
        #expect(ScoreTimelineValuesPage.Range.allCases.map(\.label) == [HLTimeRange.month.label, "3M", HLTimeRange.all.label])
    }

    @Test("the bars scrub at the middle of their day, where they stand")
    func scrubsAtMidday() throws {
        let model = try Self.model(.loading)
        let bar = try #require(model.bars.last)
        #expect(bar.midday.timeIntervalSince(bar.date) == 12 * 3600)
        #expect(HLChartScrubber.nearest(to: bar.midday, in: model.bars, date: \.midday) == bar)
    }

    @Test("Alle Werte: a day of the window is picked on the page, an older one is not; the ranges ask 30, 90, 3650 days")
    func allValues() throws {
        let model = try Self.model(.loading)
        #expect(model.isInWindow("2026-11-29", calendar: Self.calendar))
        #expect(model.isInWindow("2026-10-31", calendar: Self.calendar))
        #expect(!model.isInWindow("2026-10-30", calendar: Self.calendar))
        #expect(!model.isInWindow("2026-11-30", calendar: Self.calendar))
        #expect(ScoreTimelineValuesPage.Range.allCases.map(\.rawValue) == [30, 90, 3650])
    }

    // MARK: - Helpers

    private static func source(_ relative: String, file: String = #filePath) throws -> String {
        let root = URL(fileURLWithPath: file)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HealthLog/Screens/Insights")
        return try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private static func makeAPI(session: MockURLProtocolSession) -> APIClient {
        let env = AppEnvironment(baseURL: session.baseURL, bundleID: "dev.healthlog.app", appVersion: "0.12.0", buildNumber: "1")
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: session.configuration)
    }

    private final class Seen: Sendable {
        private let stored = Mutex<[URL]>([])

        var urls: [URL] {
            stored.withLock { $0 }
        }

        func record(_ url: URL?) {
            guard let url else { return }
            stored.withLock { $0.append(url) }
        }
    }
}

extension ScoreTimelineTests {
    // MARK: - Berechnung

    @Test("Berechnung from method alone: origin, inputs with share and window, ranges with their words, minimum, standard")
    func method() throws {
        let method = try Self.model(.loaded(Self.detail())).method
        #expect(method.origin.map(\.title) == [String(localized: "insights.scoreDetail.method.computed")])
        #expect(method.inputs.map(\.id) == ["rhr", "mood", "sleep"])
        #expect(method.inputs[0].detail == String(localized: "insights.scoreDetail.window.lastNightAgainst \(30)"))
        #expect(method.inputs[1].detail == String(localized: "insights.scoreDetail.window.days \(7)"))
        #expect(method.inputs[2].detail == String(localized: "insights.scoreDetail.window.lastNight"))
        #expect(method.inputs[0].value == HLNumberFormat.percent(25))
        #expect(method.inputs[2].value == nil)
        #expect(method.criteria.map(\.title) == [
            String(localized: "insights.scoreDetail.method.range \("70") \("100")"),
            String(localized: "insights.scoreDetail.method.range \("50") \("69")"),
            String(localized: "insights.scoreDetail.method.range \("0") \("49")"),
            String(localized: "insights.scoreDetail.method.minimum")
        ])
        #expect(method.criteria[0].value == HLScoreBand.legendWord(serverBand: "green"))
        #expect(method.criteria.last?.value == String(localized: "insights.scoreDetail.coverage \(2) \(5)"))
        #expect(method.standard.first?.title == "HealthLog 1.50")
        #expect(method.standard.first?.link == URL(string: "https://healthlog.dev/scores"))
    }

    // MARK: - Health score, stress and strain

    @Test("the health score: pillars as parts with their own band where the report has one, the withheld pillar's way to help")
    func healthScore() throws {
        let parts = #"""
        [{"key":"BLOOD_PRESSURE","value":84,"weight":0.5,"observed":{"value":128,"unit":"mmHg","asOf":"2026-11-29","label":"128/82 mmHg"},"usual":null,"valuesRoute":"/insights/blood-pressure"},
         {"key":"ACTIVITY","value":91,"weight":0.5,"observed":{"value":8432,"unit":"steps/day","asOf":"2026-11-29","label":null},"usual":null,"valuesRoute":null}]
        """#
        let detail = try Self.detail(Self.detailJSON(metric: "HEALTH_SCORE", withheld: #"["WELLBEING"]"#, components: parts))
        let model = ScoreTimelineModel.page(
            metric: "HEALTH_SCORE", title: "Gesundheitsscore", selectedDay: "2026-11-29", answer: .loaded(detail),
            frame: detail, fallbackToday: "2026-11-29", partBands: ["ACTIVITY": "red"], calendar: Self.calendar
        )
        #expect(model.factors.map(\.id) == ["BLOOD_PRESSURE", "ACTIVITY"])
        #expect(model.factors[0].label == HealthScorePresentation.label(for: .bloodPressure))
        #expect(model.factors[0].meta == "128/82 mmHg")
        #expect(model.factors[0].target == .metric(.bloodPressure))
        // The pillar's own band, never one from its number.
        #expect(model.factors[1].band == .low)
        #expect(model.factors[0].band == .good)
        #expect(model.withheld)
        let page = try Self.source("Sub/ScoreTimelinePage.swift")
        #expect(page.contains("InsightsHealthScoreWithheldRow()"))
    }

    @Test("stress and strain: no parts and no note; a load's legend reads the other way; a device's strain in the neutral ring")
    func loads() throws {
        let criteria = #"[{"range":{"min":0,"max":33},"band":"green"},{"range":{"min":67,"max":100},"band":"red"}]"#
        let stress = try Self.detail(Self.detailJSON(
            metric: "STRESS_SCORE",
            score: "71",
            band: #""red""#,
            components: "[]",
            criteria: criteria
        ))
        let model = try Self.model(.loaded(stress), metric: "STRESS_SCORE", frame: stress)
        #expect(model.factors.isEmpty && model.factorsNote == nil)
        #expect(model.isLoad && model.tone == .band(.low))
        #expect(model.method.criteria.first?.value == HLScoreBand.legendWord(serverBand: "green", isLoad: true))

        // A device's strain, as on the web: the served share of the device's
        // scale (12.4 of 21 is 59) in the neutral ring, the same number as
        // the day's bar, and whose number it is in the first line.
        let strain = try Self.detail(Self.detailJSON(metric: "STRAIN_SCORE", score: "59", band: "null", components: "[]", criteria: "[]")
            .replacingOccurrences(of: #""origin":"computed""#, with: #""origin":"device""#)
            .replacingOccurrences(of: #""coverage":{"present":3,"required":5}"#, with: #""coverage":{"present":1,"required":1}"#))
        let device = try Self.model(.loaded(strain), metric: "STRAIN_SCORE", frame: strain)
        #expect(device.tone == .neutral)
        #expect(device.scoreText == "59" && abs(device.fraction - 0.59) < 0.0001)
        #expect(device.coverage == String(localized: "insights.scores.origin.device"))
        #expect(stress.required == 5 && model.coverage == String(localized: "insights.scoreDetail.coverage \(3) \(5)"))
    }

    // MARK: - Symbols in one place

    @Test("every symbol of the page comes from ScoreFactorSymbol, one switch takes them all off")
    func symbolsInOnePlace() throws {
        #expect(ScoreFactorSymbol.isShown)
        let page = try Self.source("Sub/ScoreTimelinePage.swift")
        #expect(!page.contains("systemName"))
        #expect(!page.contains("symbol: \""))
    }
}
