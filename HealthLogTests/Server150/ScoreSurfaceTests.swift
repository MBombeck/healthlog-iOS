import Foundation
@testable import HealthLog
import Testing

// Server 1.50 score surface (HealthLog#1542, healthlog-ios-#203): the
// three rings at the head of Insights, device scores by source, the load
// words of the estimates, the safety line, and the update path from a 1.49
// server and from a device that cached its state before.

@Suite("Server 1.50: the score surface")
struct ScoreSurfaceTests {
    private let decoder = JSONDecoder.hlDefault

    private static func score(_ metric: String, _ value: Double?, band: String? = nil, status: String = "ok") -> DerivedMetricDTO {
        DerivedMetricDTO(
            metric: metric,
            status: status,
            value: value.map { .init(score: $0, band: band) },
            coverage: .init(requiredInputs: 2, presentInputs: 2, historyDays: 14, missing: []),
            confidence: .init(score: 80, band: "high"),
            provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: Date(timeIntervalSince1970: 0)),
            reason: value == nil ? "insufficient_components" : nil
        )
    }

    private static let health = HealthScore(score: 81, band: .yellow, delta: nil)

    // MARK: - The head: order and content

    @Test("the head reads Readiness, Sleep score, Health score, whatever order the batch has")
    func headOrder() {
        let metrics = [
            Self.score("STRAIN_SCORE", 61),
            Self.score("SLEEP_SCORE", 77),
            Self.score("RECOVERY_SCORE", 63),
            Self.score("READINESS", 87)
        ]
        let ids = InsightsScoreHead.tiles(metrics: metrics, healthScore: Self.health).map(\.id)
        #expect(ids == ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE"])
    }

    @Test("a score without a value leaves no gap in the head")
    func headWithoutGaps() {
        let metrics = [Self.score("READINESS", nil, status: "insufficient"), Self.score("SLEEP_SCORE", 77)]
        #expect(InsightsScoreHead.tiles(metrics: metrics, healthScore: nil).map(\.id) == ["SLEEP_SCORE"])
        #expect(InsightsScoreHead.tiles(metrics: [], healthScore: Self.health).map(\.id) == ["HEALTH_SCORE"])
        #expect(InsightsScoreHead.tiles(metrics: [], healthScore: nil).isEmpty)
    }

    @Test("the head's scores have left the grid")
    func gridWithoutHeadScores() {
        let catalogue = InsightsScoreCardsBlock.hideableCardOrder
        #expect(!catalogue.contains("READINESS"))
        #expect(!catalogue.contains("SLEEP_SCORE"))
        // The app's RECOVERY_SCORE ring stays (spec §1.9).
        #expect(catalogue.first == "RECOVERY_SCORE")
        // The estimates keep their local hide toggle, stress before strain.
        #expect(Array(catalogue.suffix(2)) == ["STRESS_SCORE", "STRAIN_SCORE"])
    }

    @Test("six scores scroll sideways on every phone column and stand side by side once they fit")
    func headRow() {
        // Column widths (window minus the page margins): iPhone SE to the open Duo.
        for width: CGFloat in [288, 343, 361, 370, 408, 434, 508, 637] {
            #expect(InsightsScoreRowLayout.row(width: width, count: 6).scrolls, "\(width)")
        }
        // iPad columns where six tiles have the ring role's 128 pt: one
        // still row. Narrower iPad columns scroll with five in view.
        for width: CGFloat in [968, 1000, 1344] {
            #expect(!InsightsScoreRowLayout.row(width: width, count: 6).scrolls, "\(width)")
        }
        for width: CGFloat in [712, 802] {
            #expect(InsightsScoreRowLayout.row(width: width, count: 6).scrolls, "\(width)")
            #expect(!InsightsScoreRowLayout.row(width: width, count: 5).scrolls, "\(width)")
        }
    }

    @Test("the course line needs two points and names its window")
    func history() {
        #expect(ScoreCourse(series: [70], windowDays: 30) == nil)
        #expect(ScoreCourse(series: nil, windowDays: 30) == nil)
        let history = ScoreCourse(series: [70, 72, 74], windowDays: 30)
        #expect(history?.caption == String(localized: "insights.scores.historyWindow \(30)"))
    }

    // MARK: - Stale readiness matches the web

    @Test("a stale readiness says Last … on … and Values from …, the web's words")
    func staleWording() throws {
        let json = Data(#"""
        {"metric":"READINESS","status":"ok",
         "value":{"score":77,"band":"green","series":[70,77],"asOfDay":"2026-11-24","fresh":false},
         "coverage":{"requiredInputs":5,"presentInputs":4,"historyDays":21,"missing":[]},
         "provenance":{"inputs":[],"source":"DAY","windowDays":30,"computedAt":"2026-11-25T06:00:00Z"},
         "reason":null}
        """#.utf8)
        let dto = try decoder.decode(DerivedMetricDTO.self, from: json)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let day = WellnessScorePresentation.shortDayText("2026-11-24", calendar: calendar, language: .current) ?? ""
        #expect(WellnessScorePresentation.lastOnText(dto, calendar: calendar) == String(localized: "insights.score.lastOn \("77") \(day)"))
        #expect(WellnessScorePresentation
            .contributorsHeading(dto, calendar: calendar) == String(localized: "insights.score.valuesFrom \(day)"))
        // No number on the ring, the course stays on the score's page.
        #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
        #expect(ScoreCourse(dto) != nil)
    }

    // MARK: - Estimates: names and load words

    @Test("stress and strain read as loads: a heavy stress is high, never low")
    func loadWords() {
        // The server bands a load the other way round: red is a high load.
        let heavy = Self.score("STRESS_SCORE", 84, band: "red")
        let calm = Self.score("STRESS_SCORE", 20, band: "green")
        let middling = Self.score("STRAIN_SCORE", 50, band: "yellow")
        #expect(Self.spokenWord(heavy) == String(localized: "insights.scores.loadBand.red"))
        #expect(Self.spokenWord(calm) == String(localized: "insights.scores.loadBand.green"))
        #expect(Self.spokenWord(middling) == String(localized: "insights.scores.loadBand.yellow"))
        #expect(Self.spokenWord(Self.score("STRESS_SCORE", 40)) == nil)
    }

    /// The word a tile's ring speaks; it is painted nowhere.
    private static func spokenWord(_ dto: DerivedMetricDTO) -> String? {
        WellnessScorePresentation.ringTone(dto).spokenWord(isLoad: WellnessScorePresentation.isLoad(dto))
    }

    @Test("the German load words are the web's")
    func germanLoadWords() throws {
        let catalog = try Self.catalog()
        #expect(Self.value(catalog, "insights.scores.loadBand.red", "de") == "hoch")
        #expect(Self.value(catalog, "insights.scores.loadBand.yellow", "de") == "mittel")
        #expect(Self.value(catalog, "insights.scores.loadBand.green", "de") == "niedrig")
        #expect(Self.value(catalog, "insights.deviceScores.stress", "de") == "Stress (Schätzwert)")
        #expect(Self.value(catalog, "insights.deviceScores.strain", "de") == "Belastung (Schätzwert)")
        // The estimates are labelled on their tiles; the label is the web's word.
        #expect(Self.value(catalog, "insights.scores.origin.estimate", "de") == "Schätzwert")
        #expect(Self.value(catalog, "insights.deviceScores.title", "de") == "Gerätewerte")
        #expect(Self.value(catalog, "insights.deviceScores.title", "en") == "Device scores")
    }

    @Test("the estimates are named as estimates")
    func estimateTitles() {
        #expect(WellnessScorePresentation.estimateTitle("STRESS_SCORE") == String(localized: "insights.deviceScores.stress"))
        #expect(WellnessScorePresentation.estimateTitle("STRAIN_SCORE") == String(localized: "insights.deviceScores.strain"))
    }

    @Test("a strain served from WHOOP's day strain is no estimate")
    func deviceStrainIsNoEstimate() throws {
        let json = Data(#"""
        {"metric":"STRAIN_SCORE","status":"ok",
         "value":{"score":86,"band":"red","series":[70,86],"device":{"value":18.1,"scaleMax":21}},
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":14,"missing":[]},
         "provenance":{"inputs":["DAY_STRAIN"],"source":"DAY","windowDays":14,"computedAt":"2026-11-25T06:00:00Z"},
         "reason":null}
        """#.utf8)
        let device = try decoder.decode(DerivedMetricDTO.self, from: json)
        #expect(device.value?.device == .init(value: 18.1, scaleMax: 21))
        #expect(WellnessScorePresentation.isDeviceStrain(device))
        // It is the device's number: labelled as one, never as an estimate.
        #expect(WellnessScorePresentation.origin(device, contract: false) == .device)
        #expect(WellnessScorePresentation.deviceStrainCaption(device)?.contains("21") == true)
        let stress = Self.score("STRESS_SCORE", 43, band: "yellow")
        let estimate = Self.score("STRAIN_SCORE", 61, band: "red")
        #expect(WellnessScorePresentation.origin(estimate, contract: false) == .estimate)
        #expect(WellnessScorePresentation.origin(stress, contract: false) == .estimate)
        #expect(WellnessScorePresentation.deviceStrainCaption(estimate) == nil)
        // Both stand at the head as the same tile, so the device's strain has
        // a card to hide like the estimate.
        #expect(InsightsScoreCardsBlock.isCardPresent("STRAIN_SCORE", in: [device]))
        #expect(InsightsScoreCardsBlock.isCardPresent("STRAIN_SCORE", in: [estimate]))
    }

    // MARK: - Every 0 to 100 score at the head

    @Test("recovery, stress and strain follow the three head scores as the same tiles, in the web's order")
    func headWithEveryScore() {
        let metrics = [
            Self.score("STRAIN_SCORE", 61, band: "red"),
            Self.score("STRESS_SCORE", 43, band: "yellow"),
            Self.score("SLEEP_SCORE", 77),
            Self.score("RECOVERY_SCORE", 63),
            Self.score("READINESS", 87)
        ]
        let shown = InsightsScoreHead.optionalScores(selection: nil, hidden: [])
        #expect(shown == ["RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"])
        #expect(InsightsScoreHead.tiles(metrics: metrics, healthScore: Self.health, optional: shown).map(\.id) == [
            "READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"
        ])
        // A score without a value gets no tile; an id that is no score of the head is ignored.
        let sparse = [Self.score("STRESS_SCORE", nil, status: "insufficient"), Self.score("STRAIN_SCORE", 61)]
        #expect(InsightsScoreHead.tiles(metrics: sparse, healthScore: nil, optional: shown + ["FITNESS_AGE"]).map(\.id) == ["STRAIN_SCORE"])
    }

    @Test("what hid a score card before the update still hides it at the head")
    func hiddenCardsStayHiddenAtTheHead() {
        // The local hide list (a long press on the card before the update).
        #expect(InsightsScoreHead.optionalScores(selection: nil, hidden: ["STRESS_SCORE"]) == ["RECOVERY_SCORE", "STRAIN_SCORE"])
        // An explicit ring selection governs recovery, the hide list the estimates.
        #expect(InsightsScoreHead.optionalScores(selection: [.medCompliance], hidden: []) == ["STRESS_SCORE", "STRAIN_SCORE"])
        #expect(InsightsScoreHead.optionalScores(selection: [.recovery], hidden: ["RECOVERY_SCORE", "STRAIN_SCORE"])
            == ["RECOVERY_SCORE", "STRESS_SCORE"])
        // None of them stands in the grid a second time.
        for id in InsightsScoreHead.optionalIDs {
            #expect(InsightsScoreCardsBlock.hideableCardOrder.contains(id), "\(id) lost its hide toggle")
        }
    }

    @Test("at the accessibility sizes the row is a grid: two columns up to AX2, one from AX3")
    func accessibilityGrid() {
        #expect(InsightsScoreRowLayout.accessibilityColumns(.accessibility1) == 2)
        #expect(InsightsScoreRowLayout.accessibilityColumns(.accessibility2) == 2)
        #expect(InsightsScoreRowLayout.accessibilityColumns(.accessibility3) == 1)
        #expect(InsightsScoreRowLayout.accessibilityColumns(.accessibility5) == 1)
    }

    // MARK: - Device scores by source

    private static func recovery(_ value: Double, _ source: MeasurementSource, daysAgo: Double, now: Date) -> HealthLog.Measurement {
        HealthLog.Measurement(
            id: UUID().uuidString,
            kind: .recoveryScore,
            recordedAt: now.addingTimeInterval(-daysAgo * 86400),
            value: .scalar(value),
            source: source
        )
    }

    @Test("a device recovery is named by its source")
    func deviceNames() {
        #expect(DeviceRecoveryPresentation.label(for: .whoop) == String(localized: "measurements.typeRecoveryScoreWhoop"))
        #expect(DeviceRecoveryPresentation.label(for: .oura) == String(localized: "measurements.typeRecoveryScoreOura"))
        #expect(DeviceRecoveryPresentation.label(for: .polar) == String(localized: "measurements.typeRecoveryScorePolar"))
        // HealthLog's own proxy is never a device's recovery.
        #expect(DeviceRecoveryPresentation.label(for: .computed) == nil)
        #expect(DeviceRecoveryPresentation.label(for: .appleHealth) == nil)
    }

    @Test("the card shows the newest device source, its own two weeks, never the proxy")
    func deviceReading() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = [
            Self.recovery(70, .computed, daysAgo: 0, now: now),
            Self.recovery(63, .whoop, daysAgo: 0.5, now: now),
            Self.recovery(58, .whoop, daysAgo: 3, now: now),
            Self.recovery(40, .whoop, daysAgo: 20, now: now),
            Self.recovery(90, .computed, daysAgo: 1, now: now)
        ]
        let reading = try #require(DeviceRecoveryPresentation.reading(rows: rows, now: now))
        #expect(reading.source == MeasurementSource.whoop)
        #expect(reading.label == String(localized: "measurements.typeRecoveryScoreWhoop"))
        #expect(reading.latest == 63)
        // Oldest first, only WHOOP, only the last 14 days.
        #expect(reading.course == [58, 63])
        // An account with only the proxy has no device card.
        #expect(DeviceRecoveryPresentation.reading(rows: [Self.recovery(70, .computed, daysAgo: 0, now: now)], now: now) == nil)
    }

    @Test("each device keeps its own scale")
    func deviceScale() {
        #expect(DeviceRecoveryPresentation.polarStatus(0) == 1)
        #expect(DeviceRecoveryPresentation.polarStatus(100) == 6)
        #expect(DeviceRecoveryPresentation.polarStatus(60) == 4)
        #expect(DeviceRecoveryPresentation.valueText(60, source: .polar)
            == String(localized: "insights.deviceScores.valueOfScale \(4) \(6)"))
        #expect(DeviceRecoveryPresentation.valueText(63, source: .whoop) == HLNumberFormat.percent(63))
        #expect(DeviceRecoveryPresentation.valueText(78.4, source: .oura) == "78")
    }

    // MARK: - Health score: safety line, tension, pillar values

    private static let reportJSON = #"""
    {"healthScore":{"pillars":[
      {"id":"BLOOD_PRESSURE","domain":"cardiometabolic","result":{"status":"ok","value":{"score":84.2,"observed":{}}}},
      {"id":"WELLBEING","domain":"mental","result":{"status":"insufficient","reason":"crisis_signposting"}},
      {"id":"LIPIDS","domain":"cardiometabolic","result":{"status":"insufficient","reason":"read_failed"}},
      {"broken":true}
    ]},"summaries":{}}
    """#

    @Test("the pillar report names a pillar withheld for safety, scores the rest, drops a broken row")
    func pillarReport() throws {
        let envelope = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(Self.reportJSON.utf8))
        let report = try #require(envelope.healthScore)
        #expect(report.pillars.count == 3)
        #expect(report.safetyPillars == [.wellbeing])
        #expect(report.scoredPillars.map(\.id) == [.bloodPressure])
        #expect(InsightsHealthScoreContent.withheldLine(report) == String(localized: "insights.healthScore.crisisWithheld"))
        #expect(InsightsHealthScoreContent.withheldLine(HealthScorePillarReport(pillars: [])) == nil)
        #expect(InsightsHealthScoreContent.withheldLine(nil) == nil)
    }

    @Test("the German withheld sentence and help link are the web's (HealthLog#1606)")
    func germanSafetyLine() throws {
        let catalog = try Self.catalog()
        #expect(Self.value(catalog, "insights.healthScore.crisisWithheld", "de")
            == "Wohlbefinden zählt nach deinem letzten Check-in nicht mit.")
        #expect(Self.value(catalog, "insights.healthScore.crisisSupportLink", "de") == "Wo du Hilfe findest")
    }

    @MainActor
    @Test("the panel shows pillar values, the failed read and the tension only with both sides")
    func panelLines() throws {
        let envelope = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(Self.reportJSON.utf8))
        let report = envelope.healthScore
        #expect(InsightsHealthScoreContent.pillarValue(.bloodPressure, in: report) == "84")
        #expect(InsightsHealthScoreContent.pillarValue(.wellbeing, in: report) == nil)
        #expect(InsightsHealthScoreContent.pillarValue(.bloodPressure, in: nil) == nil)
        let named = InsightsHealthScoreContent.readFailedLine(report)
        #expect(named?.hasPrefix(HealthScorePresentation.label(for: .lipids)) == true)
        #expect(named?.hasSuffix(String(localized: "insights.healthScore.reason.readFailed")) == true)
        // The server's named failure wins; else the report's own failed read.
        guard case let .server(_, _, message)? = InsightsHealthScoreContent.failure(report, error: nil) else {
            Issue.record("a named pillar failure is a server error with the line")
            return
        }
        #expect(message == named)
        let offline = HLError.unknown("offline")
        #expect(InsightsHealthScoreContent.failure(nil, error: offline) == offline)
        #expect(InsightsHealthScoreContent.failure(nil, error: nil) == nil)
        #expect(InsightsHealthScoreContent.tensionLine(nil) == nil)
        #expect(InsightsHealthScoreContent.tensionLine(.init(positive: ["hrv"], negative: [])) == nil)
        let line = try #require(InsightsHealthScoreContent.tensionLine(.init(
            band: "yellow",
            positive: ["hrv"],
            negative: ["sleep", "rhr"]
        )))
        #expect(line.contains(String(localized: "Heart rate variability")))
        #expect(line.contains(String(localized: "Resting heart rate")))
    }

    // MARK: - Gating and the update path

    @Test("a 1.49 payload decodes without series, device or tension and reads as before")
    func olderServer() throws {
        let json = Data(#"""
        {"metric":"STRAIN_SCORE","status":"ok","value":{"score":61,"band":"red"},
         "coverage":{"requiredInputs":1,"presentInputs":1,"historyDays":14,"missing":[]},
         "provenance":{"inputs":[],"source":"DAY","windowDays":14,"computedAt":"2026-11-25T06:00:00Z"},
         "reason":null}
        """#.utf8)
        let dto = try decoder.decode(DerivedMetricDTO.self, from: json)
        #expect(dto.value?.series == nil)
        #expect(dto.value?.device == nil)
        // Without the field the strain stays an estimate, as it always was.
        #expect(!WellnessScorePresentation.isDeviceStrain(dto))
        #expect(ScoreCourse(dto) == nil)

        let score = try decoder.decode(HealthScore.self, from: Data(#"{"score":81,"band":"yellow","delta":null}"#.utf8))
        #expect(score.tension == nil)
        // A report-less analytics answer is no report, not an error.
        let empty = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"{"summaries":{}}"#.utf8))
        #expect(empty.healthScore == nil)
    }

    @Test("a cached health score keeps its tension across the cache round trip")
    func cachedTension() throws {
        let json = Data(#"""
        {"score":81,"band":"yellow","delta":2,
         "tension":{"band":"yellow","positive":["hrv"],"negative":["sleep"]}}
        """#.utf8)
        let score = try decoder.decode(HealthScore.self, from: json)
        #expect(score.tension?.isShown == true)
        let again = try decoder.decode(HealthScore.self, from: JSONEncoder().encode(score))
        #expect(again.tension == score.tension)
        // A malformed tension costs the tension, never the score.
        let malformed = try decoder.decode(HealthScore.self, from: Data(#"{"score":81,"band":"yellow","delta":2,"tension":"x"}"#.utf8))
        #expect(malformed.score == 81)
        #expect(malformed.tension == nil)
    }

    @Test("a device that hid Readiness before keeps working: the head shows it, the stale entry changes nothing else")
    func hiddenBeforeUpdate() {
        // An old local hide list from before 1.50, with ids that left the grid.
        let hidden: Set = ["READINESS", "SLEEP_SCORE", "FITNESS_AGE"]
        let ids = InsightsScoreCardResolution.visibleOrderedIDs(
            catalogue: InsightsScoreCardsBlock.hideableCardOrder,
            selection: nil,
            hidden: hidden
        )
        #expect(ids == ["RECOVERY_SCORE", "VASCULAR_AGE_DELTA", "HRV_BALANCE", "STRESS_SCORE", "STRAIN_SCORE"])
        // The head is not a section and has no hide list: it stands as on the web.
        let head = InsightsScoreHead.tiles(metrics: [Self.score("READINESS", 87)], healthScore: nil)
        #expect(head.map(\.id) == ["READINESS"])
    }

    @Test("an explicit ring selection without Readiness no longer hides the head")
    func selectionDoesNotGovernHead() {
        let ids = InsightsScoreCardResolution.visibleOrderedIDs(
            catalogue: InsightsScoreCardsBlock.hideableCardOrder,
            selection: [.medCompliance],
            hidden: []
        )
        #expect(!ids.contains("RECOVERY_SCORE"))
        #expect(InsightsScoreHead.tiles(metrics: [Self.score("READINESS", 87), Self.score("SLEEP_SCORE", 70)], healthScore: Self.health)
            .map(\.id) == ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE"])
    }

    @Test("the pill of the device family carries the web's name")
    func pillName() {
        #expect(InsightsMetricCategory.recovery.label == String(localized: "insights.deviceScores.title"))
    }

    // MARK: - Catalog helpers

    static func catalog() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return (object as? [String: Any])?["strings"] as? [String: Any] ?? [:]
    }

    static func value(_ catalog: [String: Any], _ key: String, _ language: String) -> String? {
        let entry = catalog[key] as? [String: Any]
        let locs = entry?["localizations"] as? [String: Any]
        let unit = (locs?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
        return unit?["value"] as? String
    }
}
