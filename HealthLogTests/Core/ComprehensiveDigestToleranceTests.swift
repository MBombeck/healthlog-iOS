import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// H1 (bughunt 6): a BP target with a decimal (84.5 mmHg, the web edits in
/// 0.1 steps) used to throw inside the `Int` targets, and the single `try?`
/// around the digest erased the whole Insights digest. Each part now drops on
/// its own.
@Suite("ComprehensiveDigest tolerance (H1)")
struct ComprehensiveDigestToleranceTests {
    private let decoder = JSONDecoder.hlDefault

    @Test("a decimal BP target keeps the digest and the target itself")
    func decimalTargetKeepsDigest() throws {
        let json = Data(#"""
        {
            "summaries": { "WEIGHT": { "latest": 78.4, "avg30": 79.2 } },
            "bmi": 25.1,
            "bpClassification": "normal",
            "bpTargets": { "sysLow": 110, "sysHigh": 135.5, "diaLow": 65, "diaHigh": 84.5 }
        }
        """#.utf8)
        let digest = try #require(try decoder.decode(AIInsightResponse.self, from: json).digest)
        #expect(digest.bpTargets?.diaHigh == 84.5)
        #expect(digest.bpTargets?.sysHigh == 135.5)
        #expect(digest.bmi == 25.1)
        #expect(digest.summaries?["WEIGHT"]?.avg30 == 79.2)
    }

    @Test("an unreadable part drops alone, the rest of the digest stays")
    func unreadablePartDropsAlone() throws {
        let json = Data(#"""
        {
            "summaries": {
                "WEIGHT": { "latest": 78.4 },
                "PULSE": { "count": "many" }
            },
            "bmi": "n/a",
            "bpTargets": "custom",
            "weightBpCorrelation": { "r": "x" },
            "scatterData": [ { "weight": 78, "sysBP": 130 }, { "weight": "?" } ],
            "alerts": [ { "level": "info", "title": "T", "message": "M" } ],
            "bpPctInTarget": 71.6,
            "dataSpanDays": 92
        }
        """#.utf8)
        let digest = try #require(try decoder.decode(AIInsightResponse.self, from: json).digest)
        #expect(digest.summaries?["WEIGHT"]?.latest == 78.4)
        #expect(digest.summaries?["PULSE"] == nil)
        #expect(digest.bmi == nil)
        #expect(digest.bpTargets == nil)
        #expect(digest.weightBpCorrelation == nil)
        #expect(digest.scatterData?.count == 1)
        #expect(digest.alerts?.count == 1)
        #expect(digest.bpPctInTarget == 72)
        #expect(digest.dataSpanDays == 92)
    }

    @Test("update path: a digest cached by the previous build (whole-number targets) still decodes")
    func previousBuildCacheDecodes() throws {
        // The SWR cache stores `AIInsightResponse` through its own encoder.
        // The old build wrote `Int` targets, which is the same JSON as the
        // server's whole numbers. That stored blob must come back unchanged.
        let cached = Data(#"""
        {"recommendations":[],"citations":[],"warnings":[],
         "bpTargets":{"sysLow":120,"sysHigh":129,"diaLow":70,"diaHigh":79},
         "bpPctInTarget":71,"bmi":25.1}
        """#.utf8)
        let digest = try #require(try decoder.decode(AIInsightResponse.self, from: cached).digest)
        #expect(digest.bpTargets == BPTargets(sysLow: 120, sysHigh: 129, diaLow: 70, diaHigh: 79))
        #expect(digest.bpPctInTarget == 71)

        // And the new build's own write round-trips, decimals included.
        let fresh = AIInsightResponse(digest: ComprehensiveDigest(
            bmi: 24, bpTargets: BPTargets(sysLow: 110, sysHigh: 135, diaLow: 65, diaHigh: 84.5)
        ))
        let reread = try decoder.decode(AIInsightResponse.self, from: JSONEncoder().encode(fresh))
        #expect(reread.digest?.bpTargets?.diaHigh == 84.5)
        #expect(reread.digest?.bmi == 24)
    }
}
