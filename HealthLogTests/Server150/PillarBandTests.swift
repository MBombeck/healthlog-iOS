import Foundation
@testable import HealthLog
import Testing

/// **Every health score pillar carries its own band (HealthLog#1629).**
///
/// Server 1.50 resolves the band of each scored pillar and sends it:
/// `value.band` on the pillar report of `/api/analytics`, `band` on each
/// snapshot `healthScore.pillars` row. The pillar rings on the health score's
/// page take their colour from it. Without the field they stay neutral, and
/// the app never bands a pillar from its number. No band word is painted; the
/// row speaks it.
@Suite("Server 1.50: health score pillars carry their band")
struct PillarBandTests {
    private let decoder = JSONDecoder.hlDefault

    private static let score = HealthScore(
        score: 74,
        band: .green,
        delta: nil,
        composition: [.bloodPressure, .activity, .sleep]
    )

    // MARK: - Decoding

    @Test("the snapshot row decodes its band; null, a missing key and another shape read as no band")
    func snapshotRows() throws {
        let json = Data(#"""
        {"score":74,"band":"green","delta":null,"composition":["BLOOD_PRESSURE","ACTIVITY","SLEEP","LIPIDS"],
         "pillars":[
          {"id":"BLOOD_PRESSURE","label":"Blood pressure","value":82,"band":"green","reason":null,"reasonCode":null,"weight":0.5},
          {"id":"ACTIVITY","label":"Activity","value":64,"band":"yellow","reason":null,"reasonCode":null,"weight":0.5},
          {"id":"SLEEP","label":"Sleep","value":null,"band":null,"reason":"Not tracked","reasonCode":"not_tracked","weight":null},
          {"id":"LIPIDS","label":"Lipids","value":41,"band":7,"reason":null,"reasonCode":null,"weight":null},
          {"id":"WEIGHT","label":"Weight","value":55,"reason":null,"reasonCode":null}
         ]}
        """#.utf8)
        let score = try decoder.decode(HealthScore.self, from: json)
        let rows = try #require(score.pillars)
        #expect(rows.map(\.band) == ["green", "yellow", nil, nil, nil])
        // A band the client cannot read costs the band, never the row.
        #expect(rows.count == 5 && rows[3].value == 41)
        // The band survives the cache round trip.
        let again = try decoder.decode(HealthScore.self, from: JSONEncoder().encode(score))
        #expect(again.pillars?.map(\.band) == ["green", "yellow", nil, nil, nil])
        // The report built from the snapshot keeps it for the pillars that counted.
        let report = HealthScorePillarReport(snapshot: rows)
        #expect(report.pillars.map(\.band) == ["green", "yellow", nil, nil, nil])
    }

    @Test("the analytics report decodes value.band; a 1.49 report without it has none")
    func analyticsReport() throws {
        let current = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","domain":"cardiometabolic","result":{"status":"ok","value":{"score":84.2,"band":"green","observed":{}}}},
          {"id":"ACTIVITY","domain":"lifestyle","result":{"status":"ok","value":{"score":44,"band":"red","observed":{}}}},
          {"id":"SLEEP","domain":"lifestyle","result":{"status":"ok","value":{"score":61,"band":{"x":1},"observed":{}}}},
          {"id":"WELLBEING","domain":"mental","result":{"status":"insufficient","reason":"crisis_signposting"}}
        ]},"summaries":{}}
        """#.utf8))
        let pillars = try #require(current.healthScore?.pillars)
        #expect(pillars.map(\.band) == ["green", "red", nil, nil])
        #expect(pillars.map(\.score) == [84.2, 44, 61, nil])

        let older = try decoder.decode(AnalyticsHealthScoreEnvelope.self, from: Data(#"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","domain":"cardiometabolic","result":{"status":"ok","value":{"score":84.2,"observed":{}}}}
        ]},"summaries":{}}
        """#.utf8))
        #expect(older.healthScore?.pillars.map(\.band) == [nil])
        #expect(older.healthScore?.pillars.first?.score == 84.2)
    }

    // MARK: - The tone of a pillar's ring

    private static func report(_ band: String?, value: Double? = 82) -> HealthScorePillarReport {
        HealthScorePillarReport(pillars: [.init(id: .bloodPressure, score: value, reason: value == nil ? "not_tracked" : nil, band: band)])
    }

    @Test("a pillar's ring takes the server's band: green good, yellow fair, red low")
    func toneByBand() {
        for (band, tone) in [("green", HLScoreBand.good), ("yellow", .fair), ("red", .low)] {
            let row = ScoreDetailModel.health(Self.score, report: Self.report(band)).rows[0]
            #expect(row.tone == .band(tone), "\(band)")
            #expect(row.fraction == 0.82)
        }
        // The band is the server's, never one read off the number: a high value sent as red draws red.
        #expect(ScoreDetailModel.health(Self.score, report: Self.report("red", value: 95)).rows[0].tone == .band(.low))
    }

    @Test("without a band the pillar's ring stays neutral, whatever its value; without a value it is empty")
    func neutralWithoutBand() {
        for value: Double in [12, 55, 95] {
            #expect(ScoreDetailModel.health(Self.score, report: Self.report(nil, value: value)).rows[0].tone == .neutral)
        }
        // A word this build does not know is no band.
        #expect(ScoreDetailModel.health(Self.score, report: Self.report("purple")).rows[0].tone == .neutral)
        // A pillar that did not count draws no arc, band or not.
        let missing = ScoreDetailModel.health(Self.score, report: Self.report("green", value: nil)).rows[0]
        #expect(missing.tone == .empty && missing.fraction == nil)
        // No report at all (a 1.49 server): every row without a value.
        #expect(ScoreDetailModel.health(Self.score, report: nil).rows.allSatisfy { $0.tone == .empty })
        // The parts of every other score stay neutral: the server bands none.
        let dto = DerivedMetricDTO(
            metric: "READINESS",
            status: "ok",
            value: .init(score: 78, band: "green", components: [.init(key: "hrv", value: 82, weight: 1)]),
            coverage: .init(requiredInputs: 1, presentInputs: 1, historyDays: 30, missing: []),
            confidence: nil,
            provenance: .init(inputs: [], source: "DAY", windowDays: 30, computedAt: Date(timeIntervalSince1970: 0)),
            reason: nil
        )
        #expect(ScoreDetailModel.derived(dto, assessment: nil).rows.allSatisfy { $0.tone == .neutral })
    }

    // MARK: - Spoken, not painted

    @Test("the row speaks the band after name and value; a neutral row reads as before")
    func spokenBand() {
        let banded = ScoreDetailModel.Row(
            id: "BLOOD_PRESSURE",
            label: "Blutdruck",
            detail: "Gewichtung: 50 %",
            valueText: "82",
            fraction: 0.82,
            tone: .band(.good)
        )
        #expect(banded.spokenLabel == "Blutdruck, 82, \(HLScoreBand.good.word(isLoad: false)). Gewichtung: 50 %")
        let neutral = ScoreDetailModel.Row(id: "hrv", label: "HRV", detail: "Gewichtung: 35 %", valueText: "82", fraction: 0.82)
        #expect(neutral.spokenLabel == "HRV, 82, Gewichtung: 35 %")
        // A pillar without a value speaks no band, whatever it is handed.
        let empty = ScoreDetailModel.Row(id: "SLEEP", label: "Schlaf", detail: "Nicht erfasst", tone: .band(.good))
        #expect(empty.spokenLabel == "Schlaf, Nicht erfasst")
    }

    @Test("the page hands the ring the row's tone and paints no band word")
    func pageDrawsTheTone() throws {
        let page = try ScoreRowSources.code("Sub/ScoreDetailPage.swift")
        #expect(page.contains("tone: row.fraction == nil ? .empty : row.tone, compact: true"))
        #expect(page.contains("row.spokenLabel"))
        for word in ["scoreRing.band", "spokenWord(", ".word(", "bandWord"] {
            #expect(!page.contains(word), "the page reaches a band word: \(word)")
        }
        // The model resolves the tone from the server's band alone.
        let model = try ScoreRowSources.code("Sub/ScoreDetailModel.swift")
        #expect(model.contains("tone: .resolve(serverBand: reported?.band, hasValue: value != nil)"))
    }
}
