import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// M3, M4, M5 (bughunt 6): the correlation block takes what the server sends,
/// its channel keys, its lag and its strength tier, and names channels with
/// the web's words.
@Suite("Correlations: server vocabulary, lag and tier (M3, M4, M5)", .serialized, .mockURLSession)
struct CorrelationServerVocabularyTests {
    private static let german = Locale(identifier: "de_DE")
    private static let english = Locale(identifier: "en")

    // MARK: - M3

    @Test("server channel keys get the web's names, never the de-snaked key")
    func serverKeysAreNamed() {
        struct Expected {
            let key: String
            let german: String
            let english: String
        }
        let expectations = [
            Expected(key: "ACTIVITY_STEPS", german: "tägliche Schrittzahl", english: "daily steps"),
            Expected(key: "WEIGHT", german: "Gewicht", english: "weight"),
            Expected(key: "BLOOD_PRESSURE_SYS", german: "systolischer Blutdruck", english: "systolic blood pressure"),
            Expected(key: "HRV_RMSSD", german: "Herzratenvariabilität (RMSSD)", english: "heart-rate variability (RMSSD)"),
            Expected(key: "ENV_PM25", german: "Feinstaub (PM2,5)", english: "fine particles (PM2.5)"),
            Expected(key: "MEDICATION_COMPLIANCE", german: "Medikamententreue", english: "medication compliance")
        ]
        for item in expectations {
            #expect(InsightsCorrelationsDiscoveryBlock.label(for: item.key, locale: Self.german) == item.german, "\(item.key)")
            #expect(InsightsCorrelationsDiscoveryBlock.label(for: item.key, locale: Self.english) == item.english, "\(item.key)")
        }
    }

    @Test("a rated factor and a nutrient read in the web's frame")
    func factorAndNutrientChannels() {
        #expect(InsightsCorrelationsDiscoveryBlock.label(for: "FACTOR:work_stress", locale: Self.english)
            == "rated work stress")
        #expect(InsightsCorrelationsDiscoveryBlock.label(for: "FACTOR:work_stress", locale: Self.german)
            == "Bewertung von work stress")
        #expect(!InsightsCorrelationsDiscoveryBlock.label(for: "NUTRIENT:vitamin_d", locale: Self.english)
            .contains("NUTRIENT"))
    }

    @Test("steps and weight pairs lead to their pages and the coach scope")
    func serverKeysDrillIn() {
        #expect(InsightsCorrelationsDiscoveryBlock.drillInKind(for: "ACTIVITY_STEPS") == .steps)
        #expect(InsightsCorrelationsDiscoveryBlock.drillInKind(for: "WEIGHT") == .weight)
        #expect(InsightsCorrelationsDiscoveryBlock.scopeSource(forChannel: "ACTIVITY_STEPS") == .steps)
        #expect(InsightsCorrelationsDiscoveryBlock.scopeSource(forChannel: "WEIGHT") == .weight)
        #expect(InsightsCorrelationsDiscoveryBlock.scopeSource(forChannel: "BLOOD_PRESSURE_SYS") == .bp)
    }

    // MARK: - M4

    @Test("the headline follows lagDays: next day, the day and the day before, overnight")
    func headlineFollowsLag() {
        let nextDay = InsightsCorrelationsDiscoveryBlock.headline(for: Self.pair("ACTIVITY_STEPS", "MOOD", lag: 1))
        let sameDay = InsightsCorrelationsDiscoveryBlock.headline(for: Self.pair("ENV_PM25", "MOOD", lag: 0))
        let overnight = InsightsCorrelationsDiscoveryBlock.headline(for: Self.pair("INDOOR_CO2", "SLEEP_DURATION", lag: 0))
        // Three windows, three sentences; lag 0 never claims "the next day".
        #expect(nextDay != sameDay)
        #expect(sameDay != overnight)
        #expect(nextDay != overnight)
    }

    // MARK: - M5

    @Test("the strength word comes from the server tier, not from the raw r")
    func strengthFromTier() {
        // r = 0.42 over 20 days shrinks to 0.28: the server says "faint".
        var pair = Self.pair("ACTIVITY_STEPS", "MOOD", lag: 1, r: 0.42, tier: "faint")
        #expect(pair.strength == .weak)
        pair = Self.pair("ACTIVITY_STEPS", "MOOD", lag: 1, r: 0.55, tier: "moderate")
        #expect(pair.strength == .moderate)
        pair = Self.pair("ACTIVITY_STEPS", "MOOD", lag: 1, r: 0.2, tier: "high")
        #expect(pair.strength == .strong)
        pair = Self.pair("ACTIVITY_STEPS", "MOOD", lag: 1, r: 0.9, tier: nil)
        #expect(pair.strength == nil)
    }

    @Test("the tier and shrunk r decode from the wire")
    func tierDecodes() throws {
        let json = Data(#"""
        {"behaviour":"ACTIVITY_STEPS","outcome":"MOOD","n":20,"nEff":18.5,"r":0.42,"pValue":0.01,
         "qValue":0.05,"shrunkR":0.28,"tier":"faint","interpretation":"x","lagDays":1}
        """#.utf8)
        let pair = try JSONDecoder.hlDefault.decode(DiscoveredCorrelation.self, from: json)
        #expect(pair.tier == "faint")
        #expect(pair.shrunkR == 0.28)
        #expect(pair.nEff == 18.5)
    }

    @MainActor
    @Test("the store keeps the server's order (shrunk r), not raw |r|")
    func storeKeepsServerOrder() async {
        MockURLProtocol.install { req in
            let body = #"""
            {"data":{"discovered":[
              {"behaviour":"SLEEP_DURATION","outcome":"MOOD","n":180,"r":0.40,"pValue":0.001,"qValue":0.01,
               "shrunkR":0.38,"tier":"high","interpretation":"a","lagDays":1},
              {"behaviour":"ACTIVITY_STEPS","outcome":"MOOD","n":20,"r":0.55,"pValue":0.01,"qValue":0.05,
               "shrunkR":0.37,"tier":"moderate","interpretation":"b","lagDays":1}
            ],"pairsTested":12,"fdrQ":0.1,"minPairs":20}}
            """#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let api = CorrelationsDismissFixtures.makeAPI()
        let store = CorrelationsDismissFixtures.makeStore(api)
        await store.load()
        #expect(store.presentable.map(\.behaviour) == ["SLEEP_DURATION", "ACTIVITY_STEPS"])
    }

    // MARK: - Fixtures

    private static func pair(
        _ behaviour: String, _ outcome: String, lag: Int, r: Double = 0.41, tier: String? = "moderate"
    ) -> DiscoveredCorrelation {
        DiscoveredCorrelation(
            behaviour: behaviour, outcome: outcome, n: 42, r: r, pValue: 0.004, qValue: 0.03,
            interpretation: "x", lagDays: lag, tier: tier
        )
    }
}
