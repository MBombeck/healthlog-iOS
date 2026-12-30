import Foundation
@testable import HealthLog
import Testing

// Server 1.50 (HealthLog#1562): the health score names its weakest pillar
// (`bandSetterBand`, `bandSetterLine` beside `bandSetter`, on the digest's
// `score` and the snapshot's `healthScore`), and `SleepScoreValue.fresh` is
// true only for the night that ended this morning. The payloads follow the
// field descriptions of `docs/api/openapi.yaml` on the PR branch; the 1.49
// payloads are the same values without the new fields.

@Suite("Server 1.50: the score's weakest pillar and the sleep score's freshness")
struct ScoreSetterAndSleepFreshnessTests {
    private let decoder = JSONDecoder.hlDefault

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let setterLine = "Blood pressure: outside the reference range"

    private func healthScore(_ extra: String) throws -> HealthScore {
        let json = Data(#"{"score":79,"band":"green","delta":2,"bandSetter":"BLOOD_PRESSURE"\#(extra)}"#.utf8)
        return try decoder.decode(HealthScore.self, from: json)
    }

    private func digestScore(_ extra: String) throws -> DailyDigest.Score {
        let json = Data(#"{"value":79,"band":"green","delta":null,"bandSetter":"BLOOD_PRESSURE"\#(extra)}"#.utf8)
        return try decoder.decode(DailyDigest.Score.self, from: json)
    }

    // MARK: - The worse band

    @Test("colour and word follow the worse of band and the setter's band")
    func worseBandWins() throws {
        let red = try healthScore(#","bandSetterBand":"red","bandSetterLine":"\#(Self.setterLine)""#)
        #expect(red.band == .green)
        #expect(red.bandSetterBand == .red)
        #expect(red.displayBand == .red)
        let yellow = try healthScore(#","bandSetterBand":"yellow","bandSetterLine":"x""#)
        #expect(yellow.displayBand == .yellow)
        // The widget and the watch read the same worse band.
        #expect(WidgetSnapshot.HealthScoreGlance.make(from: red, asOf: .now)?.band == "red")
        // A setter band never lightens a worse score band.
        let redScore = HealthScore(score: 30, band: .red, delta: nil, bandSetterBand: .yellow)
        #expect(redScore.displayBand == .red)
    }

    @Test("the digest's day band is the worse of the two as well")
    func digestDayBand() throws {
        let score = try digestScore(#","bandSetterBand":"red","bandSetterLine":"\#(Self.setterLine)""#)
        #expect(score.bandSetter == "BLOOD_PRESSURE")
        #expect(score.dayBand == .red)
        #expect(HealthScoreBand.worse(raw: "yellow", nil) == .yellow)
        #expect(HealthScoreBand.worse(raw: nil, "red") == .red)
        #expect(HealthScoreBand.worse(raw: "", "nonsense") == nil)
    }

    // MARK: - The line under the ring

    @Test("the setter line stands on the score's page, not under a ring on Home nor on the Insights tile")
    func lineIsShown() throws {
        let score = try healthScore(#","bandSetterBand":"red","bandSetterLine":"\#(Self.setterLine)""#)
        #expect(score.bandSetterLine == Self.setterLine)
        #expect(ScoreDetailModel.health(score, report: nil).explanation.first == Self.setterLine)
        #expect(InsightsScoreTileModel.health(score).line == nil)
        // Alex, 28 Nov 2026: nothing under the health score's ring on Home,
        // as in the score row; the ring's spoken detail leaves it out too.
        let digest = try digestScore(#","bandSetterBand":"red","bandSetterLine":"\#(Self.setterLine)""#)
        #expect(digest.bandSetterLine == Self.setterLine)
        let home = try JSONDecoder.hlDefault.decode(
            DailyDigest.self,
            from: Data(#"{"generatedAt":"2026-11-27T06:00:00.000Z","phase":"final","sleepPending":false,"line":"","worthALook":[]}"#.utf8)
        )
        #expect(!(TodayHeroScoreRing.ringAccessibilityDetail(score: digest, digest: home) ?? "").contains(Self.setterLine))
    }

    @Test("the ring carries only the setter line, a withheld pillar is not named there (HealthLog#1606)")
    func lineWithoutSafety() throws {
        let score = try healthScore(#","bandSetterBand":"yellow","bandSetterLine":"\#(Self.setterLine)""#)
        let report = HealthScorePillarReport(pillars: [
            .init(id: .wellbeing, score: nil, reason: HealthScorePillarReport.crisisReason)
        ])
        let page = ScoreDetailModel.health(score, report: report)
        #expect(page.explanation.first == Self.setterLine)
        #expect(!page.explanation.contains(String(localized: "insights.healthScore.crisisWithheld")))
        #expect(InsightsScoreTileModel.health(score).line == nil)
        // The score's page says it instead.
        #expect(InsightsHealthScoreContent.withheldLine(report) != nil)
    }

    @Test("a 1.49 payload without the fields stays as it was")
    func legacyUnchanged() throws {
        let score = try healthScore("")
        #expect(score.bandSetterBand == nil)
        #expect(score.bandSetterLine == nil)
        #expect(score.displayBand == .green)
        #expect(!ScoreDetailModel.health(score, report: nil).explanation.contains(Self.setterLine))
        let digest = try digestScore("")
        #expect(digest.bandSetterLine == nil)
        #expect(digest.dayBand == .green)
        // A null or empty line is no line; an unknown band token no band.
        let blank = try healthScore(#","bandSetterBand":"purple","bandSetterLine":"  ""#)
        #expect(blank.bandSetterLine == nil)
        #expect(blank.displayBand == .green)
    }

    @Test("the new fields survive the cache round trip and the notice dismissal")
    func roundTrip() throws {
        let score = try healthScore(#","bandSetterBand":"red","bandSetterLine":"\#(Self.setterLine)""#)
        let data = try JSONEncoder().encode(score)
        let back = try decoder.decode(HealthScore.self, from: data)
        #expect(back == score)
        let withNotice = HealthScore(
            score: 79, band: .green, delta: nil,
            compositionNotice: HealthScoreCompositionNotice(itemKey: "k", left: [], joined: [.sleep], dismissed: false),
            bandSetterBand: .red, bandSetterLine: Self.setterLine
        )
        let dismissed = withNotice.withCompositionNoticeDismissed()
        #expect(dismissed.bandSetterLine == Self.setterLine)
        #expect(dismissed.displayBand == .red)
    }

    // MARK: - Sleep score freshness

    private func sleepScore(_ extra: String) throws -> DerivedMetricDTO {
        let json = Data(#"""
        {"metric":"SLEEP_SCORE","status":"ok",
         "value":{"score":81,"band":"green","night":"2026-11-24","asleepMinutes":440,
                  "subScores":[{"key":"duration","value":84,"weight":0.4}],
                  "series":[78,80,81]\#(extra)},
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":21,"missing":[]},
         "confidence":{"score":80,"band":"high"},
         "provenance":{"inputs":["SLEEP"],"source":"DAY","windowDays":28,"computedAt":"2026-11-26T06:00:00Z"},
         "reason":null}
        """#.utf8)
        return try decoder.decode(DerivedMetricDTO.self, from: json)
    }

    @Test("an old night's sleep score shows only 'Last 81 on Nov 24', no number, no band")
    func staleSleepShowsLastOn() throws {
        let dto = try sleepScore(#","fresh":false"#)
        #expect(dto.value?.night == "2026-11-24")
        #expect(WellnessScorePresentation.isStale(dto))
        #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
        #expect(WellnessScorePresentation.ringFraction(dto) == nil)
        #expect(WellnessScorePresentation.ringTone(dto) == .notToday)
        let day = try #require(
            WellnessScorePresentation.shortDayText("2026-11-24", calendar: Self.calendar, language: .current)
        )
        #expect(
            WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar)
                == String(localized: "insights.score.lastOn \("81") \(day)")
        )
        #expect(
            WellnessScorePresentation.contributorsHeading(dto, calendar: Self.calendar)
                == String(localized: "insights.score.valuesFrom \(day)")
        )
        // The Insights head keeps the tile, with its empty face.
        let tiles = InsightsScoreHead.tiles(metrics: [dto], healthScore: nil)
        #expect(tiles.map(\.id) == ["SLEEP_SCORE"])
    }

    @Test("this morning's night and a 1.49 sleep score stay today's ring")
    func freshAndLegacySleep() throws {
        for extra in [#","fresh":true"#, ""] {
            let dto = try sleepScore(extra)
            #expect(!WellnessScorePresentation.isStale(dto))
            #expect(WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar) == nil)
            #expect(WellnessScorePresentation.scoreValueText(dto) == "81")
            #expect(WellnessScorePresentation.ringTone(dto) == .band(.good))
        }
    }

    @Test("a stale SLEEP_SCORE ring of the snapshot keeps its wake day and carries no band")
    func staleSleepRing() throws {
        let json = Data(#"{"id":"SLEEP_SCORE","score":81,"band":null,"fresh":false,"asOfDay":"2026-11-24"}"#.utf8)
        let ring = try decoder.decode(DashboardScoreRing.self, from: json)
        #expect(ring.isStale)
        #expect(ring.shownScore == nil)
        #expect(ring.shownBand == nil)
        #expect(ring.fraction == 0)
        #expect(ring.asOfDay == "2026-11-24")
    }
}
