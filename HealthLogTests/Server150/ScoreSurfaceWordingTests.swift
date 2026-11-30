import Foundation
@testable import HealthLog
import Testing

// Server 1.50 score surface, second round (#203): the stale lines in
// every language, vendor names for device scores, the health score's course
// from `/api/insights/score-history`, and the glossary term in es.

@Suite("Server 1.50: vendor names, the health score's course, wording")
struct ScoreSurfaceWordingTests {
    private let decoder = JSONDecoder.hlDefault

    @Test("the stale lines read as the web's in every language, score and day in the web's order")
    func staleWordingCatalog() throws {
        let catalog = try ScoreSurfaceTests.catalog()
        let lastOn = "insights.score.lastOn %@ %@"
        let valuesFrom = "insights.score.valuesFrom %@"
        // Argument 1 is the score, argument 2 the day (web `staleLast`, `valuesFrom`).
        #expect(ScoreSurfaceTests.value(catalog, lastOn, "de") == "Zuletzt %1$@ am %2$@")
        #expect(ScoreSurfaceTests.value(catalog, lastOn, "en") == "Last %1$@ on %2$@")
        #expect(ScoreSurfaceTests.value(catalog, lastOn, "nl") == "Laatst %1$@ op %2$@")
        #expect(ScoreSurfaceTests.value(catalog, lastOn, "es") == "Último: %1$@ el %2$@")
        #expect(ScoreSurfaceTests.value(catalog, lastOn, "ko") == "%2$@ 마지막 값 %1$@")
        #expect(ScoreSurfaceTests.value(catalog, valuesFrom, "de") == "Werte vom %@")
        #expect(ScoreSurfaceTests.value(catalog, valuesFrom, "en") == "Values from %@")
        #expect(ScoreSurfaceTests.value(catalog, valuesFrom, "nl") == "Waarden van %@")
        #expect(ScoreSurfaceTests.value(catalog, valuesFrom, "es") == "Valores del %@")
        #expect(ScoreSurfaceTests.value(catalog, valuesFrom, "ko") == "%@ 값")
    }

    @Test("a device score's page carries the vendor's name for its newest reading")
    func vendorPageTitles() {
        #expect(DeviceRecoveryPresentation.sleepScoreLabel(for: .oura) == String(localized: "measurements.typeSleepScoreOura"))
        #expect(DeviceRecoveryPresentation.sleepScoreLabel(for: .garmin) == String(localized: "measurements.typeSleepScoreGarmin"))
        #expect(DeviceRecoveryPresentation.sleepScoreLabel(for: .withings) == String(localized: "measurements.typeSleepScoreWithings"))
        #expect(DeviceRecoveryPresentation.sleepScoreLabel(for: .whoop) == nil)
        #expect(DeviceRecoveryPresentation.pageTitle(kind: .sleepScore, latestSource: .garmin)
            == String(localized: "measurements.typeSleepScoreGarmin"))
        // Recovery keeps its own name under Gerätewerte; the card names the device.
        #expect(DeviceRecoveryPresentation.pageTitle(kind: .recoveryScore, latestSource: .whoop) == nil)
        #expect(DeviceRecoveryPresentation.brand(for: .whoop) == String(localized: "WHOOP"))
        #expect(DeviceRecoveryPresentation.brand(for: .computed) == nil)
        // HealthLog's proxy, another metric or no reading keep the metric's name.
        #expect(DeviceRecoveryPresentation.pageTitle(kind: .recoveryScore, latestSource: .computed) == nil)
        #expect(DeviceRecoveryPresentation.pageTitle(kind: .weight, latestSource: .withings) == nil)
        #expect(DeviceRecoveryPresentation.pageTitle(kind: .sleepScore, latestSource: nil) == nil)
    }

    // MARK: - Health score: course

    @Test("the health score's course reads the score-history route in day order and stays empty without days")
    func healthScoreCourse() throws {
        let json = Data(#"""
        {"data":{"score":"HEALTH_SCORE","days":30,"points":[
          {"day":"2026-11-24","value":81,"seamBreak":false},
          {"day":"2026-11-22","value":79,"seamBreak":false},
          {"day":"2026-11-23","value":80,"seamBreak":true}],
         "band":{"lo":78,"hi":84,"n":30}},"error":null}
        """#.utf8)
        let envelope = try decoder.decode(APIEnvelope<ScoreHistoryEnvelope>.self, from: json)
        #expect(envelope.data?.values == [79, 80, 81])
        let empty = try decoder.decode(
            APIEnvelope<ScoreHistoryEnvelope>.self,
            from: Data(#"{"data":{"score":"HEALTH_SCORE","days":30,"points":[],"band":null},"error":null}"#.utf8)
        )
        #expect(empty.data?.values.isEmpty == true)
        // An empty or one-day course draws no line.
        #expect(ScoreCourse(series: empty.data?.values, windowDays: 30) == nil)
        #expect(ScoreCourse(series: [79, 80, 81], windowDays: 30)?.series == [79, 80, 81])
    }

    @Test("es says Disposición in the tension line, as the glossary does")
    func spanishTension() throws {
        let value = try ScoreSurfaceTests.value(ScoreSurfaceTests.catalog(), "insights.healthScore.tension %@ %@", "es") ?? ""
        #expect(value.contains("disposición"))
        #expect(!value.contains("preparación"))
    }
}
