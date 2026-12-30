import Foundation
@testable import HealthLog
import Testing

// #203, HealthLog#1575: `band` is again the worse of the number's band and
// the worst counted pillar's band; `numberBand` (new, optional) is the band of
// the number alone. Where `bandSetterLine` stands under the ring, the ring and
// its word follow `numberBand` (fallback `band`), and the "set the colour of
// this score" sentence goes. Sentences about the day keep reading `band`.

@Suite("Server 1.50: the health score's numberBand")
struct HealthScoreNumberBandTests {
    private let decoder = JSONDecoder.hlDefault
    private static let setterLine = "Blood pressure: outside the reference range"

    private func healthScore(_ json: String) throws -> HealthScore {
        try decoder.decode(HealthScore.self, from: Data(json.utf8))
    }

    private func digestScore(_ json: String) throws -> DailyDigest.Score {
        try decoder.decode(DailyDigest.Score.self, from: Data(json.utf8))
    }

    private static let currentWire = #"""
    {"score":79,"band":"red","numberBand":"green","delta":2,"bandSetter":"BLOOD_PRESSURE",
     "bandSetterBand":"red","bandSetterLine":"Blood pressure: outside the reference range",
     "composition":["BLOOD_PRESSURE","ACTIVITY","SLEEP"]}
    """#

    @Test("the ring follows numberBand, the day keeps the worse band")
    func ringFollowsNumber() throws {
        let score = try healthScore(Self.currentWire)
        #expect(score.band == .red)
        #expect(score.numberBand == .green)
        #expect(score.ringBand == .green)
        #expect(score.displayBand == .red)
        // Widget and watch carry no setter line, so they keep the worse band.
        #expect(WidgetSnapshot.HealthScoreGlance.make(from: score, asOf: .now)?.band == "red")
        #expect(WatchSnapshot.HealthScoreGlance.make(from: score)?.band == "red")
    }

    @Test("without numberBand the ring falls back to band")
    func fallbackToBand() throws {
        let cached = try healthScore(#"{"score":79,"band":"red","delta":null,"bandSetter":"BLOOD_PRESSURE"}"#)
        #expect(cached.numberBand == nil)
        #expect(cached.ringBand == .red)
        let unknown = try healthScore(#"{"score":79,"band":"yellow","numberBand":"teal","delta":null}"#)
        #expect(unknown.numberBand == nil)
        #expect(unknown.ringBand == .yellow)
    }

    @Test("the digest score reads numberBand the same way")
    func digest() throws {
        let score = try digestScore(#"""
        {"value":79,"band":"red","numberBand":"Green","delta":null,"bandSetter":"BLOOD_PRESSURE",
         "bandSetterBand":"red","bandSetterLine":"Blood pressure: outside the reference range"}
        """#)
        #expect(score.ringBand == .green)
        #expect(score.dayBand == .red)
        let legacy = try digestScore(#"{"value":79,"band":"yellow","delta":null}"#)
        #expect(legacy.numberBand == nil)
        #expect(legacy.ringBand == .yellow)
        #expect(legacy.dayBand == .yellow)
    }

    @Test("the colour sentence goes where the setter line stands")
    func colourSentence() throws {
        let current = try healthScore(Self.currentWire)
        #expect(!InsightsHealthScoreContent.namesColourSetter(.bloodPressure, in: current))
        #expect(ScoreDetailModel.health(current, report: nil).explanation.first == Self.setterLine)
        // Builds before 1.50 had no line: the row keeps naming the setter.
        let older = try healthScore(#"{"score":62,"band":"red","delta":null,"bandSetter":"BLOOD_PRESSURE"}"#)
        #expect(InsightsHealthScoreContent.namesColourSetter(.bloodPressure, in: older))
        #expect(!InsightsHealthScoreContent.namesColourSetter(.activity, in: older))
    }

    @Test("numberBand and pillars survive the cache round trip and the notice dismissal")
    func roundTrip() throws {
        let score = try healthScore(Self.currentWire)
        let back = try decoder.decode(HealthScore.self, from: JSONEncoder().encode(score))
        #expect(back == score)
        #expect(back.numberBand == .green)
        let withNotice = HealthScore(
            score: 79, band: .red, delta: nil,
            compositionNotice: HealthScoreCompositionNotice(itemKey: "k", left: [], joined: [.sleep], dismissed: false),
            pillars: [SnapshotScorePillar(id: "SLEEP", label: "Sleep", value: 70, reason: nil, reasonCode: nil)],
            numberBand: .green
        )
        let dismissed = withNotice.withCompositionNoticeDismissed()
        #expect(dismissed.numberBand == .green)
        #expect(dismissed.pillars == withNotice.pillars)
        let digest = try digestScore(#"{"value":79,"band":"red","numberBand":"green","delta":null}"#)
        let digestBack = try decoder.decode(DailyDigest.Score.self, from: JSONEncoder().encode(digest))
        #expect(digestBack.numberBand == "green")
    }
}
