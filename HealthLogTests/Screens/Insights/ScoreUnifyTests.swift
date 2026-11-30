import Foundation
@testable import HealthLog
import Testing

/// **Every score page draws its parts and its ring by one rule** (Alex,
/// 29 Nov 2026).
///
/// The 0 to 100 of a part takes the colour of the band the server gives it:
/// a health score pillar its own `band`, a part of readiness or the sleep
/// score the band of the score's criteria that holds the number. Without
/// either the number keeps its ink. Recovery, strain and stress open their
/// page with the same ring their tile shows, a device's day strain on the
/// device's scale in the neutral ring.
@Suite("Score pages: one band rule for the parts, a ring on every page")
struct ScoreUnifyTests {
    private static let decoder = JSONDecoder.hlDefault

    private static func dto(_ json: String) throws -> DerivedMetricDTO {
        try decoder.decode(DerivedMetricDTO.self, from: Data(json.utf8))
    }

    private static let parts = #"""
    [{"key":"rhr","value":100,"weight":0.3,"observed":null,"usual":null,"valuesRoute":null},
     {"key":"hrv","value":69.6,"weight":0.3,"observed":null,"usual":null,"valuesRoute":null},
     {"key":"sleep","value":62,"weight":0.2,"observed":null,"usual":null,"valuesRoute":null},
     {"key":"mood","value":31,"weight":0.2,"observed":null,"usual":null,"valuesRoute":null}]
    """#

    private static func page(criteria: String, metric: String = "READINESS", parts: String = parts, bands: [String: String] = [:]) throws
        -> ScoreTimelineModel
    {
        let detail = try ScoreTimelineTests.detail(ScoreTimelineTests.detailJSON(metric: metric, components: parts, criteria: criteria))
        return .page(
            metric: metric, title: "x", selectedDay: detail.day, answer: .loaded(detail), frame: detail,
            fallbackToday: detail.today, partBands: bands
        )
    }

    // MARK: - The band of a part

    @Test("a part of readiness takes the band of the criterion that holds its number as shown")
    func readinessParts() throws {
        let criteria = #"[{"range":{"min":70,"max":100},"band":"green"},{"range":{"min":50,"max":69},"band":"yellow"},{"range":{"min":0,"max":49},"band":"red"}]"#
        let model = try Self.page(criteria: criteria)
        let bands = Dictionary(uniqueKeysWithValues: model.factors.map { ($0.id, $0.band) })
        #expect(bands["rhr"] == .good)
        // 69.6 shows as 70 and reads in the band of 70.
        #expect(bands["hrv"] == .good)
        #expect(bands["sleep"] == .fair)
        #expect(bands["mood"] == .low)
        // The legend of "Berechnung" words the same ranges.
        #expect(model.method.criteria.count == 3 + 1)
    }

    @Test("without criteria (a device's number) a part keeps its ink")
    func noCriteria() throws {
        let none = try Self.page(criteria: "[]")
        #expect(none.factors.allSatisfy { $0.band == nil })
    }

    @Test("a health score pillar takes its own band from the report, never one from its number; else the criteria")
    func pillars() throws {
        let pillars = #"""
        [{"key":"BLOOD_PRESSURE","value":84,"weight":0.4,"observed":null,"usual":null,"valuesRoute":null},
         {"key":"ACTIVITY","value":91,"weight":0.3,"observed":null,"usual":null,"valuesRoute":null},
         {"key":"SLEEP","value":null,"weight":0.3,"observed":null,"usual":null,"valuesRoute":null}]
        """#
        let criteria = #"[{"range":{"min":70,"max":100},"band":"green"},{"range":{"min":0,"max":69},"band":"red"}]"#
        let model = try Self.page(criteria: criteria, metric: "HEALTH_SCORE", parts: pillars, bands: ["ACTIVITY": "red", "SLEEP": "green"])
        #expect(model.factors.map(\.band) == [.good, .low, nil])
        let report = try Self.decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","domain":"cardiometabolic","result":{"status":"ok","value":{"score":84,"band":"green","observed":{}}}},
          {"id":"ACTIVITY","domain":"lifestyle","result":{"status":"ok","value":{"score":91,"band":"red","observed":{}}}},
          {"id":"SLEEP","domain":"lifestyle","result":{"status":"ok","value":{"score":61,"observed":{}}}}
        ]},"summaries":{}}
        """#.utf8)).healthScore
        #expect(InsightsHealthScoreContent.pillarBands(report) == ["BLOOD_PRESSURE": "green", "ACTIVITY": "red"])
    }

    @Test("the coloured number is spoken with its band's word; a plain one without")
    func spoken() {
        let banded = ScoreTimelineModel.Factor(id: "rhr", label: "Ruhepuls", valueText: "96", band: .good)
        #expect(banded.spokenLabel == "Ruhepuls, 96, \(HLScoreBand.good.word())")
        let plain = ScoreTimelineModel.Factor(id: "rhr", label: "Ruhepuls", valueText: "96")
        #expect(plain.spokenLabel == "Ruhepuls, 96")
    }

    @Test("a part's number reads at 4.5 to 1 on the card in every band, light and dark (WCAG 1.4.3)")
    func textContrast() {
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ value: UInt32) -> Double {
                let c = Double(value & 0xFF) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(hex >> 16) + 0.7152 * channel(hex >> 8) + 0.0722 * channel(hex)
        }
        func contrast(_ lhs: UInt32, _ rhs: UInt32) -> Double {
            let (a, b) = (luminance(lhs), luminance(rhs))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        for band in HLScoreBand.allCases {
            let token = HLScoreBandPalette.textToken(for: band)
            #expect(contrast(token.light, 0xFAF8F5) >= 4.5, "\(band) light")
            #expect(contrast(token.dark, 0x1A1B1F) >= 4.5, "\(band) dark")
        }
        // Only the fair band needs a darker step; the others are the ring's colours.
        #expect(HLScoreBandPalette.textToken(for: .good) == HLScoreBandPalette.good)
        #expect(HLScoreBandPalette.textToken(for: .low) == HLScoreBandPalette.low)
        #expect(HLScoreBandPalette.textToken(for: .fair).dark == HLScoreBandPalette.fair.dark)
    }

    // MARK: - The ring on every page

    private static func load(_ metric: String, value: String) throws -> DerivedMetricDTO {
        try dto(#"""
        {"metric":"\#(metric)","status":"ok",
         "value":\#(value),
         "coverage":{"requiredInputs":2,"presentInputs":2,"historyDays":30,"missing":[]},
         "confidence":{"score":90,"band":"high"},
         "provenance":{"inputs":["hrv"],"source":"DAY","windowDays":30,"computedAt":"2026-11-29T06:00:00Z"},
         "reason":null}
        """#)
    }

    @Test("strain, stress and recovery open their page with the ring of their tile")
    func ringOnEveryPage() throws {
        let stress = try Self.load("STRESS_SCORE", value: #"{"score":71,"band":"red","origin":"estimate","series":[60,71]}"#)
        let ring = try #require(ScoreDetailModel.derived(stress, assessment: nil, contract: true).ring)
        #expect(ring.value == "71")
        #expect(ring.tone == .band(.low))
        #expect(ring.isLoad)

        let recovery = try Self.load("RECOVERY_SCORE", value: #"{"score":83,"band":"green","origin":"device","deviceSource":"WHOOP"}"#)
        let recoveryRing = try #require(ScoreDetailModel.derived(recovery, assessment: nil, contract: true).ring)
        #expect(recoveryRing.value == "83")
        #expect(recoveryRing.tone == .band(.good))
    }

    @Test("a device's day strain stands on the device's scale in the neutral ring, as on its tile")
    func deviceStrain() throws {
        let strain = try Self.load(
            "STRAIN_SCORE",
            value: #"{"score":59,"band":"yellow","origin":"device","deviceSource":"WHOOP","device":{"value":12.4,"scaleMax":21}}"#
        )
        let model = ScoreDetailModel.derived(strain, assessment: nil, contract: true)
        let ring = try #require(model.ring)
        #expect(ring.tone == .neutral)
        #expect(ring.value == HLNumberFormat.decimal(12.4, fractionDigits: 1))
        #expect(abs(ring.fraction - 12.4 / 21) < 0.0001)
        guard case let .score(fraction, value, tone, _) = InsightsScoreTileModel.derived(strain, contract: true).dial else {
            Issue.record("the strain tile shows no score ring")
            return
        }
        #expect(fraction == ring.fraction && value == ring.value && tone == ring.tone)
        // Whose number it is stands beside the ring, once.
        #expect(model.origin.label != nil)
        #expect(!model.sections.contains(.explanation))
    }
}
