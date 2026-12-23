import Foundation
@testable import HealthLog
import Testing

/// **#228 (server 1.51, HealthLog PR #1983): the activity pillar counts
/// exercise.** The ACTIVITY pillar's `value.activityParts` on
/// `/api/analytics`, its reading in weekly minutes when the exercise part
/// decides ("3 Std. 13 Min./Woche"), the two parts in "Berechnung" as on
/// the web, `deltaIdentity` and `scoreVersion` 5, and that a 1.50 payload
/// reads exactly as before.
@Suite("Activity pillar parts (server 1.51, #228)")
struct ActivityPartsTests {
    // MARK: - Wire

    nonisolated static let exerciseParts = #"""
    {"decidedBy":"exercise","capped":true,
     "steps":{"score":30,"stepsPerDay":3100,"plateau":10000},
     "exercise":{"score":80,"aerobicScore":100,"strengthScore":50,"moderateMinPerWeek":120,"vigorousMinPerWeek":40,"strengthDaysPerWeek":1}}
    """#

    nonisolated static func activityPillar(parts: String?, unit: String = "min/week", identity: String = "ACTIVITY_EXERCISE") -> String {
        let block = parts.map { #","activityParts":\#($0)"# } ?? ""
        return #"""
        {"id":"ACTIVITY","domain":"lifestyle","result":{"status":"ok","value":{"score":80,"band":"green",
          "observed":{"value":200,"unit":"\#(unit)","label":"","asOf":"2026-12-09","sources":[]},
          "reference":{"kind":"guideline-band","low":150,"high":300,"label":"150 to 300 min/week","source":"WHO 2020"},
          "noiseFloor":5\#(block),"deltaEligible":true,"deltaIdentity":"\#(identity)"}}}
        """#
    }

    nonisolated static func report(_ pillar: String) -> String {
        #"{"pillars":[\#(pillar),{"id":"SLEEP","result":{"status":"ok","value":{"score":90,"band":"green","deltaIdentity":"SLEEP"}}}],"scoreVersion":5}"#
    }

    static func decodeReport(_ json: String) throws -> HealthScorePillarReport {
        try JSONDecoder().decode(HealthScorePillarReport.self, from: Data(json.utf8))
    }

    static func detail(unit: String, value: Double, day: String = "2026-12-09") throws -> ScoreDetail {
        let json = #"""
        {"metric":"HEALTH_SCORE","day":"\#(day)","today":"2026-12-09","score":80,"band":"green",
         "components":[{"key":"ACTIVITY","value":80,"weight":0.5,"observed":{"value":\#(value),"unit":"\#(unit)","asOf":"2026-12-09","label":null},"usual":null,"valuesRoute":"/insights/steps"},
                       {"key":"SLEEP","value":90,"weight":0.5,"observed":{"value":420,"unit":"min/night","asOf":"2026-12-09","label":null},"usual":null,"valuesRoute":"/insights/sleep"}],
         "days":[{"day":"2026-12-09","value":80}],
         "method":{"origin":"computed","inputs":[
           {"key":"ACTIVITY","weight":0.5,"window":{"unit":"day","count":28,"against":null}},
           {"key":"ACTIVITY_STEPS","weight":null,"window":{"unit":"day","count":28,"against":null}},
           {"key":"ACTIVITY_EXERCISE","weight":null,"window":{"unit":"day","count":28,"against":null}},
           {"key":"SLEEP","weight":0.5,"window":{"unit":"day","count":28,"against":null}}],
           "criteria":[{"range":{"min":70,"max":100},"band":"green"}],"minimum":null,"standard":null}}
        """#
        return try JSONDecoder.hlDefault.decode(ScoreDetail.self, from: Data(json.utf8))
    }

    // MARK: - Decoding

    @Test("activityParts decode on the ACTIVITY pillar with deltaIdentity ACTIVITY_EXERCISE")
    func decodesTheParts() throws {
        let report = try Self.decodeReport(Self.report(Self.activityPillar(parts: Self.exerciseParts)))
        let activity = try #require(report.pillars.first { $0.id == .activity })
        let parts = try #require(activity.activityParts)
        #expect(parts.decidedBy == .exercise && parts.capped)
        #expect(parts.steps == HealthScoreActivityParts.Steps(score: 30, stepsPerDay: 3100, plateau: 10000))
        #expect(parts.exercise?.moderateMinPerWeek == 120 && parts.exercise?.vigorousMinPerWeek == 40)
        #expect(parts.exercise?.strengthDaysPerWeek == 1)
        #expect(activity.score == 80)
        #expect(report.pillars.first { $0.id == .sleep }?.activityParts == nil, "other pillars carry none")
    }

    @Test("every deltaIdentity of the activity pillar decodes, null parts included", arguments: [
        "ACTIVITY_STEPS", "ACTIVITY_STEPS_EXERCISE", "ACTIVITY_EXERCISE"
    ])
    func toleratesDeltaIdentities(_ identity: String) throws {
        let parts = #"{"decidedBy":"steps","capped":false,"steps":{"score":78,"stepsPerDay":7837,"plateau":10000},"exercise":null}"#
        let report = try Self.decodeReport(Self.report(Self.activityPillar(parts: parts, unit: "steps/day", identity: identity)))
        #expect(report.pillars.map(\.id) == [.activity, .sleep])
        #expect(report.pillars.first?.activityParts?.decidedBy == .steps)
        #expect(report.pillars.first?.activityParts?.exercise == nil)
    }

    @Test("parts of an unknown shape are none, never a lost pillar")
    func unknownDeciderDropsOnlyTheParts() throws {
        let parts = #"{"decidedBy":"swimming","capped":false,"steps":null,"exercise":null}"#
        let report = try Self.decodeReport(Self.report(Self.activityPillar(parts: parts)))
        #expect(report.pillars.first?.id == .activity && report.pillars.first?.score == 80)
        #expect(report.pillars.first?.activityParts == nil)
    }

    @Test("scoreVersion 5 decodes, and the seam reads as a change in the method")
    func scoreVersionFive() throws {
        let score = try JSONDecoder().decode(
            HealthScore.self,
            from: Data(#"{"score":72,"band":"green","delta":null,"deltaReason":"algorithm_changed","scoreVersion":5}"#.utf8)
        )
        #expect(score.scoreVersion == 5)
        #expect(score.narratableDelta == nil)
        #expect(score.deltaReason?.isMeasurementArtefact == true)
    }

    // MARK: - The reading and "Berechnung"

    @Test("decided by exercise the reading is a duration a week, never steps")
    func readingInWeeklyMinutes() throws {
        let detail = try Self.detail(unit: "min/week", value: 200)
        let line = ScoreTimelineModel.readingLine(
            metric: "HEALTH_SCORE",
            key: "ACTIVITY",
            observed: detail.components.first?.observed,
            usual: nil
        )
        #expect(line == String(localized: "insights.scoreDetail.perWeek \(HLTimeFormat.duration(200 * 60))"))
        #expect(line != String(localized: "insights.scoreDetail.stepsPerDay \(HLValueFormat.number(200, fractionDigits: 0 ... 0))"))
        // A usual in the same unit reads the same way.
        let withUsual = ScoreTimelineModel.readingLine(
            metric: "HEALTH_SCORE",
            key: "ACTIVITY",
            observed: detail.components.first?.observed,
            usual: 150
        )
        #expect(withUsual?.contains(String(localized: "insights.scoreDetail.perWeek \(HLTimeFormat.duration(150 * 60))")) == true)
    }

    @Test("the two parts in Berechnung are named as their measurements, without a weight of their own")
    func methodNamesTheParts() throws {
        let detail = try Self.detail(unit: "min/week", value: 200)
        let method = ScoreTimelineModel.method(detail.method, metric: "HEALTH_SCORE", isLoad: false)
        let rows = Dictionary(uniqueKeysWithValues: method.inputs.map { ($0.id, $0) })
        #expect(rows["ACTIVITY_STEPS"]?.title == String(localized: "Steps"))
        #expect(rows["ACTIVITY_EXERCISE"]?.title == String(localized: "Exercise minutes"))
        #expect(rows["ACTIVITY_STEPS"]?.value == nil && rows["ACTIVITY_EXERCISE"]?.value == nil)
        #expect(rows["ACTIVITY"]?.title == HealthScorePresentation.label(for: .activity))
    }

    // MARK: - Against 1.50 nothing changes

    @Test("a 1.50 payload: steps per day and no parts, as before")
    func server150Unchanged() throws {
        let report = try Self.decodeReport(Self.report(Self.activityPillar(parts: nil, unit: "steps/day", identity: "ACTIVITY_STEPS")))
        #expect(report.pillars.first?.activityParts == nil)
        let detail = try Self.detail(unit: "steps/day", value: 7837)
        let line = ScoreTimelineModel.readingLine(
            metric: "HEALTH_SCORE",
            key: "ACTIVITY",
            observed: detail.components.first?.observed,
            usual: nil
        )
        #expect(line == String(localized: "insights.scoreDetail.stepsPerDay \(HLValueFormat.number(7837, fractionDigits: 0 ... 0))"))
        let rows = ScoreTimelineModel.method(detail.method, metric: "HEALTH_SCORE", isLoad: false).inputs
        #expect(rows.first?.title == HealthScorePresentation.label(for: .activity))
    }
}
