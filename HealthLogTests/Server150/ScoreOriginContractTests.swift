import Foundation
@testable import HealthLog
import Testing

// Server 1.50, feature `insights.score-origin` (HealthLog#1603, #203):
// the server says whose number a recovery, stress or strain score is
// (`value.origin`, `value.deviceSource`) and what share each pillar has in
// the health score. The label reads those fields and infers nothing; a 1.49
// server, which sends neither, shows what it showed before.

@Suite("Server 1.50: score origin")
struct ScoreOriginContractTests {
    private static let decoder = JSONDecoder.hlDefault

    /// A derived score as the wire carries it. `value` is the inside of the
    /// value object after `score` and `band`.
    private static func wire(_ metric: String, value extra: String = "", inputs: String = "[]") throws -> DerivedMetricDTO {
        let json = #"""
        {"metric":"\#(metric)","status":"ok",
         "value":{"score":61,"band":"yellow"\#(extra.isEmpty ? "" : "," + extra)},
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":14,"missing":[]},
         "confidence":{"score":90,"band":"high"},
         "provenance":{"inputs":\#(inputs),"source":"DAY","windowDays":14,"computedAt":"2026-11-27T05:00:00Z"},
         "reason":null}
        """#
        return try decoder.decode(DerivedMetricDTO.self, from: Data(json.utf8))
    }

    private static let estimateLabel = String(localized: "insights.scores.origin.estimate")
    private static let deviceLabel = String(localized: "insights.scores.origin.device")
    private static let scores = ["RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"]

    // MARK: - The label comes from `origin`

    @Test("each origin labels each score the same way, with the key and without it", arguments: scores, [true, false])
    func labelFromOrigin(metric: String, contract: Bool) throws {
        let estimate = try Self.wire(metric, value: #""origin":"estimate","deviceSource":null"#)
        let device = try Self.wire(metric, value: #""origin":"device","deviceSource":"WHOOP""#)
        let computed = try Self.wire(metric, value: #""origin":"computed","deviceSource":null"#)
        #expect(estimate.value?.origin?.raw == "estimate")
        #expect(device.value?.deviceSource?.raw == "WHOOP")

        #expect(WellnessScorePresentation.origin(estimate, contract: contract) == .estimate)
        #expect(WellnessScorePresentation.origin(estimate, contract: contract).label == Self.estimateLabel)
        #expect(WellnessScorePresentation.origin(device, contract: contract) == .device)
        #expect(WellnessScorePresentation.origin(device, contract: contract).label == Self.deviceLabel)
        // HealthLog's own blend carries no label, as on the web.
        #expect(WellnessScorePresentation.origin(computed, contract: contract) == .healthLog)
        #expect(WellnessScorePresentation.origin(computed, contract: contract).label == nil)
        // The detail carries the same label as the tile.
        #expect(ScoreDetailModel.derived(estimate, assessment: nil, contract: contract).origin == .estimate)
        #expect(ScoreDetailModel.derived(device, assessment: nil, contract: contract).origin == .device)
    }

    @Test("with an origin nothing is inferred from inputs, components or value.device", arguments: [true, false])
    func noInferenceBesideOrigin(contract: Bool) throws {
        // A WHOOP marker in the inputs does not make a computed recovery a device's.
        let recovery = try Self.wire("RECOVERY_SCORE", value: #""origin":"computed""#, inputs: #"["WHOOP_RECOVERY"]"#)
        #expect(WellnessScorePresentation.source(recovery, contract: contract) == ScoreSource(origin: .healthLog))
        // A device reading beside the score does not make an estimate a device's.
        let strain = try Self.wire("STRAIN_SCORE", value: #""origin":"estimate","device":{"value":12.4,"scaleMax":21}"#)
        #expect(WellnessScorePresentation.origin(strain, contract: contract) == .estimate)
        // Stress was always an estimate here; the server's word wins.
        let stress = try Self.wire("STRESS_SCORE", value: #""origin":"device","deviceSource":"GARMIN""#)
        #expect(WellnessScorePresentation.source(stress, contract: contract) == ScoreSource(origin: .device, device: .garmin))
        // Components do not decide either: a device recovery stays one.
        let parts = #""origin":"device","deviceSource":"OURA","components":[{"key":"hrv","value":80,"weight":1}]"#
        #expect(try WellnessScorePresentation.origin(Self.wire("RECOVERY_SCORE", value: parts), contract: contract) == .device)
    }

    @Test("a server with the key that sends no origin gets no label", arguments: scores)
    func keyWithoutOriginHasNoLabel(metric: String) throws {
        let plain = try Self.wire(metric)
        #expect(plain.value?.origin == nil)
        #expect(WellnessScorePresentation.origin(plain, contract: true).label == nil)
        let model = ScoreDetailModel.derived(plain, assessment: nil, contract: true)
        #expect(model.origin.label == nil)
        // Without a stated origin the page does not call the number an estimate.
        #expect(!model.breakdownNote.contains(String(localized: "insights.scores.estimateNoFactors")))
        #expect(!model.breakdownNote.contains(String(localized: "insights.scores.deviceNoFactors")))
        // Even with the earlier hints in the payload.
        let hinted = try Self.wire(metric, value: #""device":{"value":12.4,"scaleMax":21}"#, inputs: #"["WHOOP_RECOVERY"]"#)
        #expect(WellnessScorePresentation.origin(hinted, contract: true).label == nil)
    }

    @Test("an origin this build does not know, or one of the wrong type, costs no score and shows no label", arguments: [true, false])
    func unknownOrMalformedOrigin(contract: Bool) throws {
        let newer = try Self.wire("STRESS_SCORE", value: #""origin":"blended","deviceSource":"WHOOP""#)
        #expect(newer.value?.score == 61)
        #expect(WellnessScorePresentation.origin(newer, contract: contract).label == nil)

        let malformed = try Self.wire("STRESS_SCORE", value: #""origin":7,"deviceSource":{"id":"WHOOP"}"#)
        #expect(malformed.value?.score == 61, "a malformed additive field must not cost the score")
        #expect(malformed.value?.origin?.raw == nil)
        // No readable word is no origin: with the key no label.
        #expect(WellnessScorePresentation.origin(malformed, contract: true).label == nil)

        // A source this build does not know still reads as a device's number.
        let unknownDevice = try Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":"FUTURE_RING""#)
        #expect(WellnessScorePresentation.source(unknownDevice, contract: contract) == ScoreSource(origin: .device))
        let unnamed = try Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":null"#)
        #expect(WellnessScorePresentation.source(unnamed, contract: contract) == ScoreSource(origin: .device))
    }

    @Test("only the three wellness scores read an origin")
    func otherScoresIgnoreOrigin() throws {
        let readiness = try Self.wire("READINESS", value: #""origin":"device","deviceSource":"WHOOP""#)
        #expect(WellnessScorePresentation.origin(readiness, contract: true) == .healthLog)
        #expect(WellnessScorePresentation.origin(readiness, contract: false) == .healthLog)
    }

    @Test("origin and deviceSource survive the cache round trip")
    func cacheRoundTrip() throws {
        let device = try Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":"POLAR""#)
        let again = try Self.decoder.decode(DerivedMetricDTO.self, from: JSONEncoder.hlDefault.encode(device))
        #expect(again.value?.origin == "device")
        #expect(again.value?.deviceSource == "POLAR")
        #expect(again == device)
        let plain = try Self.wire("STRESS_SCORE")
        #expect(try Self.decoder.decode(DerivedMetricDTO.self, from: JSONEncoder.hlDefault.encode(plain)) == plain)
    }

    // MARK: - The device by name

    @Test("deviceSource names the device's own recovery", arguments: [
        ("WHOOP", MeasurementSource.whoop, "measurements.typeRecoveryScoreWhoop"),
        ("OURA", MeasurementSource.oura, "measurements.typeRecoveryScoreOura"),
        ("POLAR", MeasurementSource.polar, "measurements.typeRecoveryScorePolar")
    ])
    func deviceSourceNamesTheVendor(wire: String, device: MeasurementSource, key: String) throws {
        let dto = try Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":"\#(wire)""#)
        let source = WellnessScorePresentation.source(dto, contract: true)
        #expect(source == ScoreSource(origin: .device, device: device))
        let catalog = try ScoreSurfaceTests.catalog()
        let name = try #require(ScoreSurfaceTests.value(catalog, key, "de"))
        #expect(WellnessScorePresentation.deviceRecoveryName(source) == DeviceRecoveryPresentation.label(for: device))
        #expect(WellnessScorePresentation.deviceRecoveryName(source) == name)

        let model = ScoreDetailModel.derived(dto, assessment: nil, contract: true)
        #expect(model.origin.label == Self.deviceLabel)
        #expect(model.breakdownNote == [String(localized: "insights.scores.deviceNoFactors")])
        let vendor = try #require(name.split(separator: " ").first.map(String.init))
        // What the score is, its caveat and the line under the card all name
        // this device, and no other one.
        for text in [model.whatIs, model.caveat, model.footnotes.first] {
            let text = try #require(text)
            #expect(text.contains(vendor), "\(wire): \(text)")
            for other in ["WHOOP", "Oura", "Polar"] where other != vendor {
                #expect(!text.contains(other), "\(wire) is named as \(other): \(text)")
            }
        }
    }

    @Test("WHOOP keeps the sentences it had; Oura and Polar get their own name in the same sentences")
    func vendorSentences() throws {
        let whoop = try ScoreDetailModel.derived(
            Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":"WHOOP""#),
            assessment: nil,
            contract: true
        )
        #expect(whoop.whatIs == String(localized: "How well your body has bounced back, taken straight from your WHOOP recovery."))
        #expect(whoop.caveat == String(localized: "From your WHOOP recovery — descriptive, not a clinical recovery measure."))
        #expect(whoop.footnotes.first?.hasSuffix(String(localized: "insights.provenance.recovery.whoop")) == true)

        let oura = try ScoreDetailModel.derived(
            Self.wire("RECOVERY_SCORE", value: #""origin":"device","deviceSource":"OURA""#),
            assessment: nil,
            contract: true
        )
        let name = String(localized: "measurements.typeRecoveryScoreOura")
        #expect(oura.whatIs == String(localized: "insights.recovery.device.whatIs \(name)"))
        #expect(oura.caveat == String(localized: "insights.recovery.device.caveat \(name)"))
        #expect(oura.footnotes.first?.hasSuffix(String(localized: "insights.provenance.recovery.device \(name)")) == true)
    }

    @Test("a device without a recovery name of its own is labelled a device and never called WHOOP")
    func deviceWithoutAName() throws {
        for value in [#""origin":"device","deviceSource":"GARMIN""#, #""origin":"device","deviceSource":null"#] {
            let dto = try Self.wire("RECOVERY_SCORE", value: value)
            let model = ScoreDetailModel.derived(dto, assessment: nil, contract: true)
            #expect(model.origin == .device)
            #expect(model.breakdownNote == [String(localized: "insights.scores.deviceNoFactors")])
            #expect(model.caveat?.contains("WHOOP") == false)
            #expect(model.whatIs?.contains("WHOOP") == false)
            // The line under the card is the window alone.
            #expect(model.footnotes.first == InsightsDerivedCopy.provenanceLine(for: dto.provenance))
        }
    }

    @Test("a device's strain shows its reading and the device label; an estimate the web's one sentence")
    func strainAndStressDetail() throws {
        let deviceStrain = try ScoreDetailModel.derived(
            Self.wire("STRAIN_SCORE", value: #""origin":"device","deviceSource":"WHOOP","device":{"value":12.4,"scaleMax":21}"#),
            assessment: nil,
            contract: true
        )
        #expect(deviceStrain.origin == .device)
        #expect(deviceStrain.breakdownNote.first?.contains("21") == true)
        #expect(deviceStrain.breakdownNote.last == String(localized: "insights.strain.deviceSource"))

        let stress = try ScoreDetailModel.derived(
            Self.wire("STRESS_SCORE", value: #""origin":"estimate""#),
            assessment: nil,
            contract: true
        )
        #expect(stress.breakdownNote == [
            String(localized: "insights.scores.estimateNoFactors"),
            String(localized: "insights.stress.method")
        ])
        let strain = try ScoreDetailModel.derived(
            Self.wire("STRAIN_SCORE", value: #""origin":"estimate""#),
            assessment: nil,
            contract: true
        )
        #expect(strain.breakdownNote == [
            String(localized: "insights.scores.estimateNoFactors"),
            String(localized: "insights.strain.method")
        ])
    }

    // MARK: - A 1.49 server

    @Test("a 1.49 payload labels and reads exactly as before")
    func olderServerUnchanged() throws {
        // 1.49 sends no origin and announces no key.
        let stress = try Self.wire("STRESS_SCORE", inputs: #"["STRESS_SCORE"]"#)
        let strain = try Self.wire("STRAIN_SCORE", inputs: #"["STRAIN_SCORE"]"#)
        let deviceStrain = try Self.wire(
            "STRAIN_SCORE",
            value: #""device":{"value":18.1,"scaleMax":21}"#,
            inputs: #"["DAY_STRAIN"]"#
        )
        let recovery = try Self.wire("RECOVERY_SCORE", inputs: #"["RECOVERY_SCORE"]"#)
        let whoop = try Self.wire("RECOVERY_SCORE", inputs: #"["WHOOP_RECOVERY"]"#)
        for dto in [stress, strain, deviceStrain, recovery, whoop] {
            #expect(dto.value?.origin == nil)
            #expect(dto.value?.deviceSource == nil)
        }

        #expect(WellnessScorePresentation.origin(stress, contract: false).label == Self.estimateLabel)
        #expect(WellnessScorePresentation.origin(strain, contract: false).label == Self.estimateLabel)
        #expect(WellnessScorePresentation.origin(deviceStrain, contract: false).label == Self.deviceLabel)
        #expect(WellnessScorePresentation.origin(recovery, contract: false).label == nil)
        #expect(WellnessScorePresentation.source(whoop, contract: false) == ScoreSource(origin: .device, device: .whoop))

        let stressModel = ScoreDetailModel.derived(stress, assessment: nil, contract: false)
        #expect(stressModel.breakdownNote == [
            String(localized: "insights.scores.estimateNoFactors"),
            String(localized: "insights.stress.method")
        ])
        let recoveryModel = ScoreDetailModel.derived(recovery, assessment: nil, contract: false)
        #expect(recoveryModel.breakdownNote == [String(localized: "insights.recovery.method")])
        #expect(recoveryModel.caveat == InsightsDerivedCopy.caveat(for: "RECOVERY_SCORE"))
        #expect(recoveryModel.whatIs == InsightsDerivedCopy.whatIs(for: "RECOVERY_SCORE"))
        #expect(recoveryModel.footnotes.first?.hasSuffix(String(localized: "insights.provenance.recovery.hrv")) == true)
        let whoopModel = ScoreDetailModel.derived(whoop, assessment: nil, contract: false)
        #expect(whoopModel.breakdownNote == [String(localized: "insights.scores.deviceNoFactors")])
        #expect(whoopModel.caveat == String(localized: "From your WHOOP recovery — descriptive, not a clinical recovery measure."))
        #expect(whoopModel.footnotes.first?.hasSuffix(String(localized: "insights.provenance.recovery.whoop")) == true)

        // The health score of a 1.49 server: pillars from /api/analytics, no weights, no line.
        let report = try Self.decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","result":{"status":"ok","value":{"score":84}}},
          {"id":"SLEEP","result":{"status":"ok","value":{"score":70}}}],
          "composite":{"status":"ok","value":{"score":77,"band":"green","composition":["BLOOD_PRESSURE","SLEEP"]}}}}
        """#.utf8)).healthScore
        let score = HealthScore(score: 77, band: .green, delta: nil, composition: [.bloodPressure, .sleep])
        let model = ScoreDetailModel.health(score, report: report)
        #expect(model.rows.map(\.valueText) == ["84", "70"])
        #expect(model.rows.allSatisfy { $0.detail == nil })
    }

    @Test("the key is insights.score-origin and is remembered from the version answer")
    func featureKey() throws {
        #expect(ServerFeatureKey.scoreOrigin.rawValue == "insights.score-origin")
        let defaults = try #require(UserDefaults(suiteName: "score-origin-\(UUID().uuidString)"))
        #expect(!ServerFeatureKeys.isOpen(.scoreOrigin, defaults: defaults))
        ServerFeatureKeys.record(["insights.score-origin", "daily.morning"], defaults: defaults)
        #expect(ServerFeatureKeys.isOpen(.scoreOrigin, defaults: defaults))
        ServerFeatureKeys.record(["daily.morning"], defaults: defaults)
        #expect(!ServerFeatureKeys.isOpen(.scoreOrigin, defaults: defaults))
    }
}

/// The health score's pillar weights (`healthScore.pillars[].weight` on the
/// snapshot, `composite.value.weights` on `/api/analytics`) and the web's
/// words for the label and the sentences without parts.
@Suite("Server 1.50: pillar weights and the web's score words")
struct ScorePillarWeightTests {
    private static let decoder = JSONDecoder.hlDefault

    private static let health = HealthScore(score: 78, band: .green, delta: 2, composition: [.bloodPressure, .glycaemia, .activity, .sleep])

    private static func weightLine(_ percent: Int) -> String {
        String(localized: "Weight · \(HLNumberFormat.percent(percent))")
    }

    @Test("the snapshot's pillar weights stand in the pillar rows, as on every other score")
    func weightsFromSnapshot() throws {
        let score = try Self.decoder.decode(HealthScore.self, from: Data(#"""
        {"score":78,"band":"green","delta":2,"composition":["BLOOD_PRESSURE","GLYCAEMIA","ACTIVITY","SLEEP"],
         "pillars":[
          {"id":"BLOOD_PRESSURE","label":"Blutdruck","value":82,"reason":null,"reasonCode":null,"weight":0.25},
          {"id":"GLYCAEMIA","label":"Blutzucker","value":90,"reason":null,"reasonCode":null,"weight":0.25},
          {"id":"ACTIVITY","label":"Aktivität","value":64,"reason":null,"reasonCode":null,"weight":0.25},
          {"id":"SLEEP","label":"Schlaf","value":76,"reason":null,"reasonCode":null,"weight":0.25},
          {"id":"WELLBEING","label":"Wohlbefinden","value":null,"reason":"Nicht erfasst","reasonCode":"not_tracked","weight":null}]}
        """#.utf8))
        #expect(score.pillars?.map(\.weight) == [0.25, 0.25, 0.25, 0.25, nil])
        let report = try HealthScorePillarReport(snapshot: #require(score.pillars))
        #expect(report.pillars.map(\.weight) == [0.25, 0.25, 0.25, 0.25, nil])
        let model = ScoreDetailModel.health(score, report: report)
        #expect(model.rows.map(\.detail) == Array(repeating: Self.weightLine(25), count: 4))
        // The same words as a derived score's row.
        let part = ScoreDetailModel.row(for: .init(key: "hrv", value: 80, weight: 0.25), canOpenMood: false)
        #expect(model.rows[0].detail == part.detail)
        #expect(try ScoreSurfaceTests.value(ScoreSurfaceTests.catalog(), "Weight · %@", "de") == "Gewichtung: %@")
    }

    @Test("three counted pillars read a third each")
    func thirds() {
        let third = 1.0 / 3.0
        let rows = [HealthScorePillar.bloodPressure, .activity, .sleep].map {
            SnapshotScorePillar(id: $0.rawValue, label: nil, value: 80, reason: nil, reasonCode: nil, weight: third)
        }
        let score = HealthScore(score: 80, band: .green, delta: nil, composition: [.bloodPressure, .activity, .sleep])
        let model = ScoreDetailModel.health(score, report: HealthScorePillarReport(snapshot: rows))
        #expect(model.rows.map(\.detail) == Array(repeating: Self.weightLine(33), count: 3))
    }

    @Test("a null or missing weight shows no weighting, and a weight never stands on a pillar that did not count")
    func nullWeight() throws {
        let score = try Self.decoder.decode(HealthScore.self, from: Data(#"""
        {"score":78,"band":"green","delta":2,"composition":["BLOOD_PRESSURE","ACTIVITY","SLEEP"],
         "pillars":[
          {"id":"BLOOD_PRESSURE","label":"Blutdruck","value":82,"reason":null,"reasonCode":null,"weight":null},
          {"id":"ACTIVITY","label":"Aktivität","value":64,"reason":null,"reasonCode":null},
          {"id":"SLEEP","label":"Schlaf","value":76,"reason":null,"reasonCode":null,"weight":"half"},
          {"id":"WELLBEING","label":"Wohlbefinden","value":null,"reason":"Nicht erfasst","reasonCode":"not_tracked","weight":0.25}]}
        """#.utf8))
        // A weight of the wrong type costs the weight, not the row.
        #expect(score.pillars?.count == 4)
        let report = try HealthScorePillarReport(snapshot: #require(score.pillars))
        #expect(report.pillars.allSatisfy { $0.weight == nil })
        let model = ScoreDetailModel.health(score, report: report)
        #expect(model.rows.count == 3)
        #expect(model.rows.allSatisfy { $0.detail == nil })
        #expect(model.rows.map(\.valueText) == ["82", "64", "76"])
        // A snapshot cached before the field round-trips without one.
        let cached = try Self.decoder.decode(HealthScore.self, from: JSONEncoder.hlDefault.encode(score))
        #expect(cached.pillars == score.pillars)
    }

    @Test("without snapshot pillars the weights come from composite.value.weights on /api/analytics")
    func weightsFromAnalytics() throws {
        let report = try #require(Self.decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","result":{"status":"ok","value":{"score":82}}},
          {"id":"GLYCAEMIA","result":{"status":"ok","value":{"score":90}}},
          {"id":"ACTIVITY","result":{"status":"ok","value":{"score":64}}},
          {"id":"SLEEP","result":{"status":"ok","value":{"score":76}}},
          {"id":"WELLBEING","result":{"status":"insufficient","reason":"not_tracked"}}],
          "composite":{"status":"ok","value":{"score":78,"band":"green",
            "composition":["BLOOD_PRESSURE","GLYCAEMIA","ACTIVITY","SLEEP"],
            "weights":[{"id":"BLOOD_PRESSURE","weight":0.25},{"id":"GLYCAEMIA","weight":0.25},
                       {"id":"ACTIVITY","weight":0.25},{"broken":true},{"id":"WELLBEING","weight":0.25}]}}}}
        """#.utf8)).healthScore)
        // A broken entry costs its own weight only; a pillar that did not
        // count carries none whatever the list says.
        #expect(report.pillars.map(\.weight) == [0.25, 0.25, 0.25, nil, nil])
        let model = ScoreDetailModel.health(Self.health, report: report)
        #expect(model.rows.map(\.detail) == [Self.weightLine(25), Self.weightLine(25), Self.weightLine(25), nil])
    }

    @Test("an analytics answer with a composite that carries no weights reads as before")
    func analyticsWithoutWeights() throws {
        for composite in [
            #""composite":{"status":"insufficient","reason":"too_few_pillars"}"#,
            #""composite":{"status":"ok","value":{"score":78,"weights":null}}"#,
            #""composite":{"status":"ok","value":{"score":78,"weights":"none"}}"#,
            #""composite":7"#
        ] {
            let report = try #require(Self.decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
            {"healthScore":{"pillars":[{"id":"BLOOD_PRESSURE","result":{"status":"ok","value":{"score":82}}}],\#(composite)}}
            """#.utf8)).healthScore, "\(composite) cost the report")
            #expect(report.pillars.map(\.score) == [82])
            #expect(report.pillars.map(\.weight) == [nil])
        }
    }

    @Test("a row that names the colour's pillar keeps that line beside its weight")
    func weightBesideColourLine() {
        let score = HealthScore(score: 60, band: .red, delta: nil, composition: [.bloodPressure, .sleep], bandSetter: .bloodPressure)
        let report = HealthScorePillarReport(pillars: [
            .init(id: .bloodPressure, score: 40, reason: nil, weight: 0.5),
            .init(id: .sleep, score: 80, reason: nil, weight: 0.5)
        ])
        let model = ScoreDetailModel.health(score, report: report)
        #expect(model.rows[0].detail == "\(Self.weightLine(50)), \(String(localized: "insights.healthScore.setsColour"))")
        #expect(model.rows[1].detail == Self.weightLine(50))
    }

    // MARK: - The web's words

    @Test("the label and the sentences without parts are the web's, in all five languages")
    func webWording() throws {
        let catalog = try ScoreSurfaceTests.catalog()
        let expected: [String: [String: String]] = [
            "insights.scores.origin.estimate": [
                "de": "Schätzwert", "en": "Estimate", "nl": "Schatting", "ko": "추정치", "es": "Estimación"
            ],
            "insights.scores.origin.device": [
                "de": "Gerätewert", "en": "Device value", "nl": "Apparaatwaarde", "ko": "기기 값", "es": "Valor del dispositivo"
            ],
            "insights.scores.estimateNoFactors": [
                "de": "Aus deinen Herzdaten berechnet, nicht von einem Gerät gemeldet.",
                "en": "Worked out from your heart data, not reported by a device.",
                "nl": "Berekend uit je hartgegevens, niet door een apparaat gemeld.",
                "ko": "기기가 보고한 값이 아니라 심장 데이터로 계산했어요.",
                "es": "Calculado a partir de tus datos cardíacos, no informado por un dispositivo."
            ],
            "insights.scores.deviceNoFactors": [
                "de": "Dieser Wert kommt fertig von deinem Gerät. Einzelne Faktoren liefert es nicht mit.",
                "en": "This value comes ready-made from your device. It does not report individual factors.",
                "nl": "Deze waarde komt kant-en-klaar van je apparaat. Losse factoren levert het niet mee.",
                "ko": "이 값은 기기에서 계산된 그대로 들어와요. 개별 요인은 제공되지 않아요.",
                "es": "Este valor llega ya calculado de tu dispositivo. No incluye factores individuales."
            ]
        ]
        for (key, values) in expected {
            for (language, value) in values {
                #expect(ScoreSurfaceTests.value(catalog, key, language) == value, "\(key) [\(language)]")
            }
        }
        // The app's own sentences made way for the web's.
        #expect(catalog["insights.scores.breakdown.device"] == nil)
        #expect(catalog["insights.deviceScores.estimatesSubtitle"] == nil)
    }
}
