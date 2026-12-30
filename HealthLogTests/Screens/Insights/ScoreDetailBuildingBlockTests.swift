import Foundation
@testable import HealthLog
import Testing

/// **Every score opens the same detail.**
///
/// The sleep score's detail is the reference: the explanation, then "Was
/// zählt hier rein" with one row per value that counts, then what the score
/// is. Readiness, the health score, recovery, strain and stress used to lay
/// out details of their own. Now each of them hands a ``ScoreDetailModel``
/// to ``ScoreDetailPage``.
///
/// Two halves: the models of all scores fill the same sections in the same
/// order, and no score sheet in the sources lays out a page of its own.
@Suite("Every score uses the one detail building block")
struct ScoreDetailBuildingBlockTests {
    private static func dto(
        _ metric: String,
        score: Double = 70,
        band: String? = "green",
        components: [DerivedMetricDTO.Contributor]? = nil,
        subScores: [DerivedMetricDTO.Contributor]? = nil,
        device: DerivedMetricDTO.Value.DeviceReading? = nil,
        inputs: [String] = [],
        origin: DerivedMetricDTO.WireToken? = nil,
        deviceSource: DerivedMetricDTO.WireToken? = nil
    ) -> DerivedMetricDTO {
        DerivedMetricDTO(
            metric: metric,
            status: "ok",
            value: .init(
                score: score,
                band: band,
                components: components,
                subScores: subScores,
                device: device,
                origin: origin,
                deviceSource: deviceSource
            ),
            coverage: .init(requiredInputs: 2, presentInputs: 2, historyDays: 30, missing: []),
            confidence: .init(score: 80, band: "high"),
            provenance: .init(inputs: inputs, source: "DAY", windowDays: 30, computedAt: Date(timeIntervalSince1970: 0)),
            reason: nil
        )
    }

    private static let assessment = DerivedMetricDTO.Assessment(text: "Dein Wert liegt heute bei 70.", source: nil, updatedAt: nil)

    private static let readinessParts: [DerivedMetricDTO.Contributor] = [
        .init(key: "hrv", value: 82, weight: 0.35),
        .init(key: "rhr", value: 74, weight: 0.25),
        .init(key: "sleep", value: 69, weight: 0.25),
        .init(key: "mood", value: 60, weight: 0.15)
    ]

    private static let sleepParts: [DerivedMetricDTO.Contributor] = [
        .init(key: "sufficiency", value: 72, weight: 0.3),
        .init(key: "efficiency", value: 81, weight: 0.25),
        .init(key: "consistency", value: nil, weight: 0.45, gap: "no_main_sleep")
    ]

    private static let sleep = ScoreDetailModel.derived(dto("SLEEP_SCORE", subScores: sleepParts), assessment: assessment)

    private static let health = HealthScore(
        score: 81,
        band: .yellow,
        delta: 3,
        composition: [.bloodPressure, .sleep, .activity],
        bandSetter: .bloodPressure,
        bandSetterLine: "Blutdruck: außerhalb des Referenzbereichs"
    )

    /// The models of every score the app shows, with the device variants:
    /// as a server before `insights.score-origin` sends them, and as a server
    /// with the key does.
    private static var all: [ScoreDetailModel] {
        let strainReading = DerivedMetricDTO.Value.DeviceReading(value: 12.4, scaleMax: 21)
        let before: [ScoreDetailModel] = [
            .derived(dto("READINESS", components: readinessParts), assessment: assessment, contract: false),
            .derived(dto("RECOVERY_SCORE", components: readinessParts), assessment: assessment, contract: false),
            .derived(dto("RECOVERY_SCORE", inputs: ["WHOOP_RECOVERY"]), assessment: assessment, contract: false),
            .derived(dto("STRAIN_SCORE", band: "yellow"), assessment: assessment, contract: false),
            .derived(dto("STRAIN_SCORE", device: strainReading, inputs: ["DAY_STRAIN"]), assessment: assessment, contract: false),
            .derived(dto("STRESS_SCORE", band: "red"), assessment: assessment, contract: false)
        ]
        let with: [ScoreDetailModel] = [
            .derived(dto("RECOVERY_SCORE", components: readinessParts, origin: "computed"), assessment: assessment, contract: true),
            .derived(dto("RECOVERY_SCORE", origin: "device", deviceSource: "WHOOP"), assessment: assessment, contract: true),
            .derived(dto("RECOVERY_SCORE", origin: "device", deviceSource: "OURA"), assessment: assessment, contract: true),
            .derived(dto("RECOVERY_SCORE", origin: "device", deviceSource: "POLAR"), assessment: assessment, contract: true),
            .derived(dto("STRAIN_SCORE", band: "yellow", origin: "estimate"), assessment: assessment, contract: true),
            .derived(
                dto("STRAIN_SCORE", device: strainReading, origin: "device", deviceSource: "WHOOP"),
                assessment: assessment,
                contract: true
            ),
            .derived(dto("STRESS_SCORE", band: "red", origin: "estimate"), assessment: assessment, contract: true),
            // A server with the key that states no origin: no label, same shape.
            .derived(dto("STRESS_SCORE", band: "red"), assessment: assessment, contract: true)
        ]
        return [sleep] + before + with + [.health(health, report: nil)]
    }

    // MARK: - One shape

    @Test("the reference: the sleep score shows explanation, what counts, what it is")
    func sleepScoreIsTheReference() {
        #expect(Self.sleep.sections == [.explanation, .contributors, .whatIs])
        #expect(Self.sleep.explanation == [Self.assessment.text])
        #expect(Self.sleep.contributorsHeading == String(localized: "What counts here"))
        #expect(Self.sleep.rows.map(\.id) == ["sufficiency", "efficiency", "consistency"])
        // A value shows its weight, a withheld one the reason in its place.
        #expect(Self.sleep.rows[0].detail == String(localized: "Weight · \(HLNumberFormat.percent(30))"))
        #expect(Self.sleep.rows[0].valueText == "72")
        #expect(Self.sleep.rows[2].valueText == nil)
        #expect(Self.sleep.rows[2].detail == String(localized: "sleep.score.gap.noMainSleep"))
        #expect(Self.sleep.origin == .healthLog)
    }

    @Test("every score fills the same sections in the same order as the sleep score")
    func everyScoreHasTheSameShape() {
        for model in Self.all {
            // Explanation, then what counts (rows, or the sentence in their
            // place), then what the score is: never another order, never
            // another section, never two answers to "what counts".
            let middle: ScoreDetailModel.Section = model.rows.isEmpty ? .breakdownNote : .contributors
            #expect(model.sections == [.explanation, middle, .whatIs], "\(model.id) has its own shape: \(model.sections)")
            #expect(model.contributorsHeading == Self.sleep.contributorsHeading, "\(model.id) names its rows differently")
            #expect(model.whatIs?.isEmpty == false, "\(model.id) does not say what it is")
            #expect(!model.whatIsTitle.isEmpty)
        }
    }

    @Test("a source without parts says so in a sentence, never in empty rows")
    func sourcesWithoutPartsSayso() {
        let whoop = ScoreDetailModel.derived(
            Self.dto("RECOVERY_SCORE", origin: "device", deviceSource: "WHOOP"),
            assessment: nil,
            contract: true
        )
        #expect(whoop.rows.isEmpty)
        #expect(whoop.origin == .device)
        #expect(whoop.breakdownNote == [String(localized: "insights.scores.deviceNoFactors")])
        // A server before the key reads the same from its WHOOP marker.
        #expect(ScoreDetailModel.derived(Self.dto("RECOVERY_SCORE", inputs: ["WHOOP_RECOVERY"]), assessment: nil, contract: false) == whoop)
        // The label stands beside the ring at the head, once; without an
        // assessment the sentence follows the ring directly.
        #expect(whoop.ring != nil)
        #expect(whoop.sections == [.breakdownNote, .whatIs])

        let stress = ScoreDetailModel.derived(Self.dto("STRESS_SCORE", origin: "estimate"), assessment: nil, contract: true)
        #expect(stress.origin == .estimate)
        #expect(stress.breakdownNote == [
            String(localized: "insights.scores.estimateNoFactors"),
            String(localized: "insights.stress.method")
        ])
        #expect(ScoreDetailModel.derived(Self.dto("STRESS_SCORE"), assessment: nil, contract: false) == stress)

        let strain = ScoreDetailModel.derived(Self.dto("STRAIN_SCORE", origin: "estimate"), assessment: nil, contract: true)
        #expect(strain.origin == .estimate)
        #expect(strain.breakdownNote.first == String(localized: "insights.scores.estimateNoFactors"))
        #expect(strain.breakdownNote.last == String(localized: "insights.strain.method"))
        #expect(ScoreDetailModel.derived(Self.dto("STRAIN_SCORE"), assessment: nil, contract: false) == strain)

        let deviceStrain = ScoreDetailModel.derived(
            Self.dto("STRAIN_SCORE", device: .init(value: 12.4, scaleMax: 21), origin: "device", deviceSource: "WHOOP"),
            assessment: nil,
            contract: true
        )
        #expect(ScoreDetailModel.derived(
            Self.dto("STRAIN_SCORE", device: .init(value: 12.4, scaleMax: 21)),
            assessment: nil,
            contract: false
        ) == deviceStrain)
        #expect(deviceStrain.origin == .device)
        #expect(deviceStrain.breakdownNote.count == 2)
        #expect(deviceStrain.breakdownNote.last == String(localized: "insights.strain.deviceSource"))
        #expect(deviceStrain.breakdownNote.first?.contains("21") == true)
        // The window the number rests on stays, as the line under the card.
        #expect(deviceStrain.footnotes.first == InsightsDerivedCopy.provenanceLine(for: Self.dto("STRAIN_SCORE").provenance))
    }

    @Test("recovery shows its parts when the server sends them, as Readiness does")
    func computedRecoveryHasRows() {
        let model = ScoreDetailModel.derived(
            Self.dto("RECOVERY_SCORE", components: Self.readinessParts, origin: "computed"),
            assessment: nil,
            contract: true
        )
        #expect(model.origin == .healthLog)
        #expect(ScoreDetailModel.derived(
            Self.dto("RECOVERY_SCORE", components: Self.readinessParts),
            assessment: nil,
            contract: false
        ) == model)
        #expect(model.rows.map(\.id) == ["hrv", "rhr", "sleep", "mood"])
        #expect(model.rows[0].target == .metric(.hrv))
        #expect(model.rows[3].target == .mood)
        #expect(model.breakdownNote.isEmpty)
        // Without a way to the mood page its row is plain.
        let plain = ScoreDetailModel.derived(
            Self.dto("READINESS", components: Self.readinessParts),
            assessment: nil,
            canOpenMood: false
        )
        #expect(plain.rows[3].target == nil)
    }

    @Test("the health score's pillars are its rows, the server's lines its explanation")
    func healthScoreUsesTheSameShape() {
        let model = ScoreDetailModel.health(Self.health, report: nil, restModeLine: "Ruhephase")
        #expect(model.id == "HEALTH_SCORE")
        #expect(model.rows.map(\.id) == [HealthScorePillar.bloodPressure, .sleep, .activity].map(\.rawValue))
        // Without the pillar report (a 1.49 server) the rows stand without values.
        #expect(model.rows.allSatisfy { $0.valueText == nil && $0.fraction == nil })
        #expect(model.explanation.first == Self.health.bandSetterLine)
        #expect(model.explanation.contains("Ruhephase"))
        #expect(model.explanation.contains { $0.contains(InsightsHealthScoreContent.comparisonLine(Self.health) ?? "?") })
        // The server's line stands under the title, so no row repeats it.
        #expect(model.rows.allSatisfy { $0.detail == nil })
    }

    @Test("a score that rests on an earlier day shows no assessment and names the day over its rows")
    func staleScore() {
        let stale = DerivedMetricDTO(
            metric: "READINESS",
            status: "ok",
            value: .init(score: 77, band: "green", components: Self.readinessParts, asOfDay: "2026-11-24", fresh: false),
            coverage: .init(requiredInputs: 2, presentInputs: 2, historyDays: 30, missing: []),
            confidence: nil,
            provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: Date(timeIntervalSince1970: 0)),
            reason: nil
        )
        let model = ScoreDetailModel.derived(stale, assessment: Self.assessment)
        #expect(model.explanation.isEmpty)
        #expect(model.contributorsHeading == WellnessScorePresentation.contributorsHeading(stale))
        #expect(model.sections == [.contributors, .whatIs])
    }

    // MARK: - No sheet of its own

    private nonisolated static func insightsSources(file: String = #filePath) -> URL {
        // <repo>/HealthLogTests/Screens/Insights/<this file> → <repo>/HealthLog/Screens/Insights
        URL(fileURLWithPath: file)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HealthLog/Screens/Insights")
            .resolvingSymlinksInPath()
    }

    private static func source(_ relative: String) throws -> String {
        try String(contentsOf: insightsSources().appendingPathComponent(relative), encoding: .utf8)
    }

    @Test("the score sheets draw the shared page and lay out nothing themselves")
    func scoreSheetsUseTheSharedPage() throws {
        for file in ["Sub/WellnessScoreDetailSheet.swift", "Sub/InsightsHealthScoreSheet.swift"] {
            let source = try Self.source(file)
            #expect(source.contains("ScoreDetailPage("), "\(file) does not draw the shared detail page")
            // The page's own parts belong to the building block alone.
            for own in ["HLPage {", "HLSectionHeader(", "HLInsightProse(", "HLSourcesLink(", "HLScoreRing("] {
                #expect(!source.contains(own), "\(file) lays out \(own) itself")
            }
        }
    }

    @Test("both tile hosts present the one score sheet")
    func tileHostsPresentTheOneSheet() throws {
        for file in ["Sub/InsightsScoreHead.swift", "Sub/InsightsScoreCardsBlock.swift"] {
            let source = try Self.source(file)
            #expect(source.contains("InsightsScoreDetailRoute(detail:"), "\(file) does not present the one score sheet")
            #expect(!source.contains("WellnessScoreDetailSheet("), "\(file) presents a derived detail directly")
            #expect(!source.contains("InsightsHealthScoreSheet("), "\(file) presents the health detail directly")
        }
    }

    @Test("the heading over the rows is written once, in the model")
    func headingWrittenOnce() throws {
        let root = Self.insightsSources()
        let enumerator = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var files = 0
        var owners: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files += 1
            let source = try String(contentsOf: url, encoding: .utf8)
            if source.contains("\"What counts here\"") { owners.append(url.lastPathComponent) }
        }
        #expect(files > 50, "only \(files) Insights sources found: the path is wrong, the guard would pass on nothing")
        #expect(owners == ["ScoreDetailModel.swift"], "\"What counts here\" is laid out outside the model: \(owners.sorted())")
    }
}
