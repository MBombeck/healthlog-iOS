import Foundation
@testable import HealthLog
import Testing

// Server 1.50 (HealthLog#1533): `ReadinessValue` carries `asOfDay` and
// `fresh`, and every HealthLog score has one band rule that only the server
// applies. The payloads follow the `ReadinessValue` schema in
// `docs/api/openapi.yaml` on `release/v1.50.0` (the schema carries no
// `example`, so the fields are filled per its descriptions); the 1.49 payload
// is the same value without the two fields.

@Suite("Server 1.50: readiness freshness and server bands")
struct ReadinessFreshnessTests {
    private let decoder = JSONDecoder.hlDefault

    /// A Gregorian calendar in UTC, so the day text does not move with the
    /// machine's zone.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    /// `extra` is spliced into `value` after `series`, e.g.
    /// `,"asOfDay":"2026-11-24","fresh":false`; empty for a 1.49 server.
    private func readiness(_ extra: String) throws -> DerivedMetricDTO {
        let json = Data(#"""
        {"metric":"READINESS","status":"ok",
         "value":{"score":72,"band":"green",
                  "components":[{"key":"rhr","value":80,"weight":0.3},
                                {"key":"hrv","value":66,"weight":0.3},
                                {"key":"sleep","value":74,"weight":0.25},
                                {"key":"respiratory","value":null,"weight":0},
                                {"key":"mood","value":61,"weight":0.15}],
                  "series":[64,70,72]\#(extra)},
         "coverage":{"requiredInputs":5,"presentInputs":4,"historyDays":21,"missing":["respiratory"]},
         "confidence":{"score":80,"band":"high"},
         "provenance":{"inputs":["RESTING_HEART_RATE","HEART_RATE_VARIABILITY","SLEEP"],
                       "source":"DAY","windowDays":28,"computedAt":"2026-11-25T06:00:00Z"},
         "reason":null}
        """#.utf8)
        return try decoder.decode(DerivedMetricDTO.self, from: json)
    }

    private func score(_ metric: String, score: Double, band: String?) -> DerivedMetricDTO {
        DerivedMetricDTO(
            metric: metric,
            status: "ok",
            value: .init(score: score, band: band),
            coverage: .init(requiredInputs: 2, presentInputs: 2, historyDays: 14, missing: []),
            confidence: .init(score: 80, band: "high"),
            provenance: .init(
                inputs: ["HEART_RATE_VARIABILITY"],
                source: "DAY",
                windowDays: 14,
                computedAt: Date(timeIntervalSince1970: 0)
            ),
            reason: nil
        )
    }

    // MARK: - Decoding

    @Test("a fresh readiness decodes its day and is shown as today's")
    func freshDecodes() throws {
        let dto = try readiness(#","asOfDay":"2026-11-25","fresh":true"#)
        #expect(dto.value?.asOfDay == "2026-11-25")
        #expect(dto.value?.fresh == true)
        #expect(!WellnessScorePresentation.isStale(dto))
        #expect(WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar) == nil)
        #expect(WellnessScorePresentation.scoreValueText(dto) == "72")
        #expect(WellnessScorePresentation.ringFraction(dto) == 0.72)
        #expect(WellnessScorePresentation.ringTone(dto) == .band(.good))
    }

    @Test("a readiness that is not fresh has no number and no band, only the last-on line")
    func staleShowsOnlyLastOn() throws {
        let dto = try readiness(#","asOfDay":"2026-11-24","fresh":false"#)
        #expect(dto.value?.fresh == false)
        #expect(WellnessScorePresentation.isStale(dto))
        // The ring shows its empty face: no number, no fill, no band.
        #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
        #expect(WellnessScorePresentation.ringFraction(dto) == nil)
        #expect(WellnessScorePresentation.ringTone(dto) == .notToday)
        let day = try #require(
            WellnessScorePresentation.shortDayText("2026-11-24", calendar: Self.calendar, language: .current)
        )
        #expect(
            WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar)
                == String(localized: "insights.score.lastOn \("72") \(day)")
        )
    }

    @Test("the last-on day is the short day without a year")
    func shortDayWithoutYear() throws {
        #expect(WellnessScorePresentation.shortDayText("2026-11-24", calendar: Self.calendar, language: .de) == "24.11.")
        let english = try #require(
            WellnessScorePresentation.shortDayText("2026-11-24", calendar: Self.calendar, language: .en)
        )
        #expect(english.contains("Nov"))
        #expect(english.contains("24"))
        #expect(!english.contains("2026"))
    }

    @Test("the sheet of a stale readiness heads its rows with the day, without bands")
    func staleSheetHeadsRowsWithDay() throws {
        let dto = try readiness(#","asOfDay":"2026-11-24","fresh":false"#)
        let day = try #require(
            WellnessScorePresentation.shortDayText("2026-11-24", calendar: Self.calendar, language: .current)
        )
        #expect(
            WellnessScorePresentation.contributorsHeading(dto, calendar: Self.calendar)
                == String(localized: "insights.score.valuesFrom \(day)")
        )
        // The rows stay, the score carries no band.
        #expect(WellnessScorePresentation.rankedContributors(dto).count == 4)
        #expect(WellnessScorePresentation.ringTone(dto) == .notToday)
        // A fresh score keeps the usual heading.
        let fresh = try readiness(#","asOfDay":"2026-11-25","fresh":true"#)
        #expect(WellnessScorePresentation.contributorsHeading(fresh, calendar: Self.calendar) == nil)
    }

    @Test("nothing for a stale readiness says today, in any language")
    func staleWordingNeverSaysToday() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Server150
            .deletingLastPathComponent() // HealthLogTests
            .deletingLastPathComponent() // repo root
        let data = try Data(contentsOf: root.appendingPathComponent("HealthLog/Resources/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let today = ["de": "heute", "en": "today", "nl": "vandaag", "ko": "오늘", "es": "hoy"]
        for key in ["insights.score.valuesFrom %@", "insights.score.lastOn %@ %@"] {
            let entry = try #require(strings[key] as? [String: Any], "\(key)")
            let locs = try #require(entry["localizations"] as? [String: [String: [String: String]]])
            for (language, word) in today {
                let value = try #require(locs[language]?["stringUnit"]?["value"], "\(key) \(language)")
                #expect(!value.lowercased().contains(word), "\(key) \(language): \(value)")
            }
        }
    }

    @Test("a stale readiness without a readable day shows neither number nor line")
    func staleWithoutDayShowsNothing() throws {
        let dto = try readiness(#","asOfDay":"gestern","fresh":false"#)
        #expect(WellnessScorePresentation.isStale(dto))
        #expect(WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar) == nil)
        #expect(WellnessScorePresentation.scoreValueText(dto) == nil)
        #expect(WellnessScorePresentation.ringFraction(dto) == nil)
    }

    @Test("a 1.49 server without the fields reads as before")
    func updatePathWithoutFields() throws {
        let dto = try readiness("")
        #expect(dto.value?.asOfDay == nil)
        #expect(dto.value?.fresh == nil)
        #expect(!WellnessScorePresentation.isStale(dto))
        #expect(WellnessScorePresentation.lastOnText(dto, calendar: Self.calendar) == nil)
        #expect(WellnessScorePresentation.scoreValueText(dto) == "72")
        #expect(WellnessScorePresentation.ringFraction(dto) == 0.72)
        #expect(WellnessScorePresentation.ringTone(dto) == .band(.good))
        #expect(WellnessScorePresentation.rankedContributors(dto).count == 4)
    }

    @Test("a null freshness reads as a 1.49 server")
    func nullFieldsAreTolerated() throws {
        let dto = try readiness(#","asOfDay":null,"fresh":null"#)
        #expect(dto.value?.fresh == nil)
        #expect(!WellnessScorePresentation.isStale(dto))
        #expect(WellnessScorePresentation.scoreValueText(dto) == "72")
    }

    // MARK: - Bands come from the server

    @Test("stress and strain keep the server's band, which reads the other way round")
    func stressAndStrainTakeServerBand() {
        // A stress of 80 is a heavy day: the server bands it red.
        #expect(WellnessScorePresentation.ringTone(score("STRESS_SCORE", score: 80, band: "red")) == .band(.low))
        #expect(WellnessScorePresentation.ringTone(score("STRESS_SCORE", score: 20, band: "green")) == .band(.good))
        #expect(WellnessScorePresentation.ringTone(score("STRAIN_SCORE", score: 55, band: "yellow")) == .band(.fair))
        #expect(WellnessScorePresentation.ringTone(score("STRAIN_SCORE", score: 90, band: "red")) == .band(.low))
    }

    @Test("without a server band the app sets none of its own")
    func noClientSideBand() {
        for metric in ["READINESS", "SLEEP_SCORE", "RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"] {
            #expect(WellnessScorePresentation.ringTone(score(metric, score: 80, band: nil)) == .neutral)
            #expect(WellnessScorePresentation.ringTone(score(metric, score: 45, band: nil)) == .neutral)
        }
    }

    @Test("a vendor's recovery keeps the band the server sends")
    func vendorBandPassesThrough() {
        // Server 1.50 keeps the legacy ladder on the wire for a WHOOP recovery
        // (yellow from 40), so a 45 arrives yellow, not red.
        #expect(WellnessScorePresentation.ringTone(score("RECOVERY_SCORE", score: 45, band: "yellow")) == .band(.fair))
    }
}
