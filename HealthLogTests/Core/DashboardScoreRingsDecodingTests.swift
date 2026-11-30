import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// **v1.27.7 — locks the hero score-ring decode off `GET /api/dashboard/snapshot`.**
///
/// 1. `scoreRings[]` decodes in SELECTION ORDER (the render order on the hero).
/// 2. MED_COMPLIANCE carries `doses{taken,scheduled}`; the derived rings don't.
/// 3. A ring whose `id` is outside this client's closed set (a future server
///    ring) is SKIPPED — never poisons the whole array (missing-entry contract).
/// 4. An absent `scoreRings` field (older server) decodes to `[]`.
/// 5. Server 1.50: a READINESS ring that is not fresh (`band: null`,
///    `fresh: false`, `asOfDay`) STAYS, with no centre number, no fill and
///    no band; RECOVERY_SCORE carries `source`; a 1.49 ring reads as before.
@Suite("DashboardScoreRing decode")
struct DashboardScoreRingsDecodingTests {
    private let decoder = JSONDecoder.hlDefault

    private func snapshot(scoreRings: String?) -> Data {
        var fields = [
            "\"user\": {\"username\": \"anna\"}",
            "\"tiles\": {}",
            "\"briefingState\": \"ready\"",
            "\"generatedAt\": \"2026-07-08T06:00:00.000Z\""
        ]
        if let scoreRings {
            fields.append("\"scoreRings\": \(scoreRings)")
        }
        return Data("{\(fields.joined(separator: ","))}".utf8)
    }

    @Test("scoreRings decode in selection order with per-ring fields")
    func decodesInOrder() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"SLEEP_SCORE","score":82,"band":"green"},
          {"id":"READINESS","score":54,"band":"yellow"},
          {"id":"MED_COMPLIANCE","score":33,"band":"yellow","doses":{"taken":1,"scheduled":3}}
        ]
        """#))
        // Order preserved exactly as the server emitted (selection order).
        #expect(slot.scoreRings.map(\.id) == [.sleepScore, .readiness, .medCompliance])
        let sleep = slot.scoreRings[0]
        #expect(sleep.score == 82)
        #expect(sleep.band == "green")
        #expect(sleep.doses == nil)
        #expect(abs(sleep.fraction - 0.82) < 0.0001)
        // MED_COMPLIANCE carries the honest dose tally for its label.
        let meds = slot.scoreRings[2]
        #expect(meds.doses == DashboardScoreRing.Doses(taken: 1, scheduled: 3))
        #expect(meds.dosesCaption == "1/3")
    }

    @Test("an unknown (future) ring id is skipped — the array survives")
    func skipsUnknownId() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"READINESS","score":70,"band":"green"},
          {"id":"FUTURE_RING_V2","score":90,"band":"green"},
          {"id":"MED_COMPLIANCE","score":100,"band":"green","doses":{"taken":3,"scheduled":3}}
        ]
        """#))
        // The unknown middle element drops; the two known rings survive in order.
        #expect(slot.scoreRings.map(\.id) == [.readiness, .medCompliance])
        // MED_COMPLIANCE all-taken → green, never red.
        #expect(slot.scoreRings.last?.band == "green")
    }

    @Test("absent scoreRings field (older server) decodes to empty")
    func absentDecodesEmpty() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: nil))
        #expect(slot.scoreRings.isEmpty)
    }

    @Test("empty scoreRings array (all selected rings had no data) decodes empty")
    func emptyArrayDecodesEmpty() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: "[]"))
        #expect(slot.scoreRings.isEmpty)
    }

    // MARK: - Server 1.50: stale READINESS, RECOVERY source, null band

    @Test("a stale READINESS ring (band null, fresh false, asOfDay) stays, shown as old")
    func staleReadinessStays() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"READINESS","score":81,"band":null,"fresh":false,"asOfDay":"2026-11-24"},
          {"id":"MED_COMPLIANCE","score":50,"band":"yellow","doses":{"taken":1,"scheduled":2}}
        ]
        """#))
        // Before 1.50 support the non-optional band dropped this ring through
        // SkipUnknown, and the morning showed no ring at all.
        #expect(slot.scoreRings.map(\.id) == [.readiness, .medCompliance])
        let readiness = try #require(slot.scoreRings.first)
        #expect(readiness.score == 81)
        #expect(readiness.band == nil)
        #expect(readiness.fresh == false)
        #expect(readiness.asOfDay == "2026-11-24")
        #expect(readiness.isStale)
        // Old: only the track, no centre number, no fill, no band.
        #expect(readiness.shownScore == nil)
        #expect(readiness.shownBand == nil)
        #expect(readiness.fraction == 0)
    }

    @Test("a stale ring that still carries a band shows none")
    func staleRingHidesBand() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [{"id":"READINESS","score":81,"band":"green","fresh":false,"asOfDay":"2026-11-24"}]
        """#))
        let readiness = try #require(slot.scoreRings.first)
        #expect(readiness.band == "green")
        #expect(readiness.shownBand == nil)
        #expect(readiness.shownScore == nil)
    }

    @Test("a fresh READINESS ring keeps number, fill and band")
    func freshReadinessReadsAsToday() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [{"id":"READINESS","score":64,"band":"yellow","fresh":true,"asOfDay":"2026-11-26"}]
        """#))
        let readiness = try #require(slot.scoreRings.first)
        #expect(!readiness.isStale)
        #expect(readiness.shownScore == 64)
        #expect(readiness.shownBand == "yellow")
        #expect(abs(readiness.fraction - 0.64) < 0.0001)
    }

    @Test("a fresh ring without a band is neutral, never dropped")
    func freshRingWithoutBandIsNeutral() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"SLEEP_SCORE","score":77,"band":null},
          {"id":"READINESS","score":70},
          {"id":"RECOVERY_SCORE","score":55,"band":42}
        ]
        """#))
        #expect(slot.scoreRings.map(\.id) == [.sleepScore, .readiness, .recovery])
        for ring in slot.scoreRings {
            #expect(ring.band == nil)
            #expect(ring.shownBand == nil)
            #expect(ring.shownScore == ring.score)
            #if !SWIFT_PACKAGE
                // No band, no colour: the signal-dot mapping yields nothing.
                #expect(HLScoreBand(serverBand: ring.shownBand) == nil)
            #endif
        }
    }

    @Test("RECOVERY_SCORE carries the source of the row it rests on")
    func recoveryCarriesSource() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"RECOVERY_SCORE","score":63,"band":"yellow","source":"WHOOP"},
          {"id":"SLEEP_SCORE","score":80,"band":"green","source":7}
        ]
        """#))
        #expect(slot.scoreRings.map(\.id) == [.recovery, .sleepScore])
        #expect(slot.scoreRings[0].source == "WHOOP")
        // A mistyped optional field never drops the ring.
        #expect(slot.scoreRings[1].source == nil)
        #expect(slot.scoreRings[1].shownBand == "green")
    }

    @Test("a 1.49 payload reads exactly as before")
    func legacyPayloadUnchanged() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [
          {"id":"READINESS","score":54,"band":"yellow"},
          {"id":"RECOVERY_SCORE","score":71,"band":"green"},
          {"id":"MED_COMPLIANCE","score":33,"band":"yellow","doses":{"taken":1,"scheduled":3}}
        ]
        """#))
        #expect(slot.scoreRings == [
            DashboardScoreRing(id: .readiness, score: 54, band: "yellow"),
            DashboardScoreRing(id: .recovery, score: 71, band: "green"),
            DashboardScoreRing(
                id: .medCompliance, score: 33, band: "yellow",
                doses: DashboardScoreRing.Doses(taken: 1, scheduled: 3)
            )
        ])
        for ring in slot.scoreRings {
            #expect(ring.fresh == nil && ring.asOfDay == nil && ring.source == nil)
            #expect(!ring.isStale)
            #expect(ring.shownScore == ring.score)
            #expect(ring.shownBand == ring.band)
        }
    }

    @Test("a ring without id or score is still skipped, never invented")
    func ringWithoutScoreSkipped() throws {
        let slot = try decoder.decode(DashboardSnapshotBriefing.self, from: snapshot(scoreRings: #"""
        [{"id":"READINESS","band":null,"fresh":false},{"id":"SLEEP_SCORE","score":80,"band":"green"}]
        """#))
        #expect(slot.scoreRings.map(\.id) == [.sleepScore])
    }

    @Test("an encoded 1.50 ring round-trips (cached snapshot on update)")
    func roundTrips() throws {
        let ring = DashboardScoreRing(
            id: .readiness, score: 81, band: nil, fresh: false, asOfDay: "2026-11-24"
        )
        let data = try JSONEncoder().encode(ring)
        #expect(try decoder.decode(DashboardScoreRing.self, from: data) == ring)
        // A ring cached by the previous app version (band always a string).
        let old = Data(#"{"id":"READINESS","score":54,"band":"yellow"}"#.utf8)
        #expect(try decoder.decode(DashboardScoreRing.self, from: old)
            == DashboardScoreRing(id: .readiness, score: 54, band: "yellow"))
    }
}
