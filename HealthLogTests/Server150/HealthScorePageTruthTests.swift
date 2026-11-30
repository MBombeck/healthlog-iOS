import Foundation
@testable import HealthLog
import Testing

// Server 1.50 (HealthLog#1606, #203): three wire values of the health
// score change, no shape. The wellbeing pillar withheld for safety
// signposting (PHQ-9 item 9) reads "Not counted after your last check-in"
// and is no longer named at the ring; the score's page says one sentence
// with the way to Mental wellbeing. `delta` / `deltaReason` come off the
// stored score of the week before (`no_previous_window` where there is
// none). The newest `score-history` point is the headline's number. The
// payloads follow the PR's snapshot shape; the 1.49 payloads are the same
// values without the new fields.

@Suite("Server 1.50: the health score page tells the truth (HealthLog#1606)")
struct HealthScorePageTruthTests {
    private let decoder = JSONDecoder.hlDefault

    private static let serverReason = "Not counted after your last check-in"
    private static let setterLine = "Blood pressure: outside the reference range"

    /// The snapshot's `healthScore` after #1606, with the wellbeing pillar withheld.
    private static func snapshot(deltaReason: String = #""no_previous_window""#, setter: Bool = false) -> String {
        let setterFields = setter ? #","bandSetter":"BLOOD_PRESSURE","bandSetterLine":"\#(setterLine)""# : ""
        return #"""
        {"score":71,"band":"yellow","delta":null,"deltaReason":\#(deltaReason),
         "composition":["BLOOD_PRESSURE","SLEEP","ACTIVITY"]\#(setterFields),
         "pillars":[
          {"id":"BLOOD_PRESSURE","label":"Blood pressure","value":64,"reason":null,"reasonCode":null,"weight":0.3333},
          {"id":"SLEEP","label":"Sleep","value":78,"reason":null,"reasonCode":null,"weight":0.3333},
          {"id":"ACTIVITY","label":"Activity","value":71,"reason":null,"reasonCode":null,"weight":0.3333},
          {"id":"WELLBEING","label":"Wellbeing","value":null,"reason":"\#(serverReason)","reasonCode":"crisis_signposting"},
          {"id":"LIPIDS","label":"Lipids","value":null,"reason":"Not enough recent eligible data","reasonCode":"insufficient_history"}]}
        """#
    }

    private func score(_ json: String) throws -> HealthScore {
        try decoder.decode(HealthScore.self, from: Data(json.utf8))
    }

    // MARK: - The withheld pillar

    @Test("the ring names no withheld pillar, with or without the setter line")
    func notAtTheRing() throws {
        let plain = try score(Self.snapshot())
        #expect(plain.pillars?.contains { $0.reasonCode == HealthScorePillarReport.crisisReason } == true)
        #expect(plain.bandSetterLine == nil)
        #expect(InsightsScoreTileModel.health(plain).line == nil)
        let withSetter = try score(Self.snapshot(setter: true))
        // The setter line stands on the score's page; the tile's line is empty for a score with a band.
        #expect(ScoreDetailModel.health(withSetter, report: nil).explanation.first == Self.setterLine)
        #expect(InsightsScoreTileModel.health(withSetter).line == nil)
    }

    @Test("the score page says the sentence with the way to help, once, outside the explanation")
    func sentenceAndLinkOnThePage() throws {
        let score = try score(Self.snapshot())
        let report = try HealthScorePillarReport(snapshot: #require(score.pillars))
        #expect(InsightsHealthScoreContent.withheldLine(report) == String(localized: "insights.healthScore.crisisWithheld"))
        let model = ScoreDetailModel.health(score, report: report)
        // Not in the explanation and not among the footnotes, so it stands once.
        let shown = model.explanation + model.footnotes
        #expect(!shown.contains { $0.contains(Self.serverReason) })
        #expect(!shown.contains { $0.contains(String(localized: "insights.healthScore.crisisWithheld")) })
        // The withheld pillar is no row of what counts.
        #expect(!model.rows.contains { $0.id == HealthScorePillar.wellbeing.rawValue })
    }

    @Test("the way to help stands whenever a pillar is withheld, also without the server's words")
    func linkAlwaysReachable() {
        // `/api/analytics` (a 1.50 server before the snapshot rows) sends the code alone.
        let bare = HealthScorePillarReport(pillars: [
            .init(id: .bloodPressure, score: 70, reason: nil),
            .init(id: .wellbeing, score: nil, reason: HealthScorePillarReport.crisisReason)
        ])
        #expect(InsightsHealthScoreContent.withheldLine(bare) != nil)
        // The safety pillar is found by its code, whatever its label.
        let relabelled = HealthScorePillarReport(pillars: [
            .init(id: .wellbeing, score: nil, reason: HealthScorePillarReport.crisisReason, label: "", reasonText: nil)
        ])
        #expect(InsightsHealthScoreContent.withheldLine(relabelled) != nil)
        // No withheld pillar, no sentence.
        let none = HealthScorePillarReport(pillars: [.init(id: .wellbeing, score: nil, reason: "not_tracked")])
        #expect(InsightsHealthScoreContent.withheldLine(none) == nil)
        #expect(InsightsHealthScoreContent.withheldLine(nil) == nil)
    }

    @Test("the sentence and the link read as the web's in every language", arguments: [
        ("en", "Wellbeing is not counted after your last check-in.", "Where to find help"),
        ("de", "Wohlbefinden zählt nach deinem letzten Check-in nicht mit.", "Wo du Hilfe findest"),
        ("nl", "Welzijn telt niet mee na je laatste check-in.", "Waar je hulp vindt"),
        ("ko", "마지막 체크인 이후 마음 건강은 점수에 넣지 않아요.", "도움받을 수 있는 곳"),
        ("es", "El bienestar no cuenta tras tu último cuestionario.", "Dónde encontrar ayuda")
    ])
    func catalogWording(language: String, sentence: String, link: String) throws {
        let catalog = try ScoreSurfaceTests.catalog()
        #expect(ScoreSurfaceTests.value(catalog, "insights.healthScore.crisisWithheld", language) == sentence)
        #expect(ScoreSurfaceTests.value(catalog, "insights.healthScore.crisisSupportLink", language) == link)
    }

    @Test("the server's reason stays as sent, and other pillars show theirs verbatim")
    func serverReasonKept() throws {
        let score = try score(Self.snapshot())
        let report = try HealthScorePillarReport(snapshot: #require(score.pillars))
        #expect(report.safetyRows.map(\.reasonText) == [Self.serverReason])
        #expect(report.safetyRows.map(\.displayName) == ["Wellbeing"])
        #expect(report.reasonLines == ["Lipids: Not enough recent eligible data"])
    }

    // MARK: - delta and deltaReason

    @Test("every deltaReason the server names decodes with delta null and is said on the page", arguments: [
        ("no_previous_window", HealthScoreDeltaReason.noPreviousWindow),
        ("algorithm_changed", .algorithmChanged),
        ("config_changed", .configChanged),
        ("composition_changed", .compositionChanged),
        ("first_eligibility_window", .firstEligibilityWindow),
        ("below_noise_floor", .belowNoiseFloor)
    ])
    func deltaReasons(raw: String, expected: HealthScoreDeltaReason) throws {
        let score = try score(Self.snapshot(deltaReason: "\"\(raw)\""))
        #expect(score.deltaReason == expected)
        #expect(score.delta == nil)
        #expect(score.narratableDelta == nil)
        #expect(InsightsHealthScoreContent.comparisonLine(score) == HealthScorePresentation.shortLabel(for: expected))
        let model = ScoreDetailModel.health(score, report: nil)
        #expect(model.explanation.contains(HealthScorePresentation.explanation(for: expected)))
    }

    @Test("config_changed has words of its own, not the unknown fallback")
    func configChangedWording() {
        #expect(HealthScorePresentation.shortLabel(for: .configChanged)
            != HealthScorePresentation.shortLabel(for: .unknown("config_changed_v2")))
        #expect(HealthScorePresentation.explanation(for: .configChanged)
            == String(localized: "No comparison because you changed what counts toward your score."))
        #expect(HealthScoreDeltaReason.configChanged.isMeasurementArtefact)
    }

    @Test("an unknown or malformed deltaReason costs nothing but the comparison")
    func unknownDeltaReason() throws {
        let future = try score(Self.snapshot(deltaReason: #""window_moved""#))
        #expect(future.score == 71)
        #expect(future.deltaReason == .unknown("window_moved"))
        #expect(InsightsHealthScoreContent.comparisonLine(future)
            == HealthScorePresentation.shortLabel(for: .unknown("window_moved")))
        #expect(future.pillars?.count == 5)
        let malformed = try score(Self.snapshot(deltaReason: "7"))
        #expect(malformed.score == 71)
        #expect(malformed.deltaReason == nil)
        #expect(malformed.pillars?.count == 5)
        let empty = try score(Self.snapshot(deltaReason: "null"))
        #expect(empty.deltaReason == nil)
        #expect(InsightsHealthScoreContent.comparisonLine(empty) == nil)
    }

    @Test("update path: a score cached with config_changed as unknown reads back as the known case")
    func cachedReasonUpgrades() throws {
        let cached = HealthScore(score: 70, band: .green, delta: nil, deltaReason: .unknown("config_changed"))
        let data = try JSONEncoder().encode(cached)
        #expect(try decoder.decode(HealthScore.self, from: data).deltaReason == .configChanged)
    }

    // MARK: - score-history

    @Test("the newest history point is the headline's number, drawn once and kept")
    func newestPointIsTheHeadline() throws {
        let headline = try score(Self.snapshot())
        let json = Data(#"""
        {"data":{"score":"HEALTH_SCORE","days":30,"points":[
          {"day":"2026-11-25","value":69,"seamBreak":false},
          {"day":"2026-11-27","value":71,"seamBreak":false},
          {"day":"2026-11-26","value":70,"seamBreak":false}],
         "band":null},"error":null}
        """#.utf8)
        let values = try #require(decoder.decode(APIEnvelope<ScoreHistoryEnvelope>.self, from: json).data?.values)
        #expect(values == [69, 70, 71])
        #expect(values.last == Double(headline.score))
        let course = try #require(ScoreCourse(series: values, windowDays: 30))
        #expect(course.series == values, "no point added for the headline, none dropped")
    }

    // MARK: - 1.49

    @Test("a 1.49 payload without pillars and reasons reads as before")
    func legacyPayload() throws {
        let legacy = try score(#"{"score":74,"band":"green","delta":3,"composition":["BLOOD_PRESSURE","SLEEP"]}"#)
        #expect(legacy.pillars == nil)
        #expect(legacy.deltaReason == nil)
        #expect(legacy.narratableDelta == 3)
        #expect(legacy.bandSetterLine == nil)
        #expect(InsightsHealthScoreContent.withheldLine(nil) == nil)
        let model = ScoreDetailModel.health(legacy, report: nil)
        #expect(model.explanation.first == InsightsHealthScoreContent.comparisonLine(legacy))
        #expect(model.rows.map(\.id) == ["BLOOD_PRESSURE", "SLEEP"])
        #expect(model.footnotes.isEmpty)
        // The 1.49 analytics report with a withheld pillar still gets the way to help.
        let envelope = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"WELLBEING","domain":"mental","result":{"status":"insufficient","reason":"crisis_signposting"}}]}}
        """#.utf8))
        #expect(InsightsHealthScoreContent.withheldLine(envelope.healthScore) != nil)
    }
}
