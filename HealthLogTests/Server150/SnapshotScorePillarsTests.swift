import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// **#203 (server 1.50, HealthLog#1557): the score's pillars on the
/// snapshot.** `healthScore.pillars` carries each pillar's value, or the
/// worded reason it did not count, in the reader's language. With it the
/// store reads nothing from `/api/analytics` for the pillars; without it
/// (an older server, a snapshot cached before) everything stays as it was.
@MainActor
@Suite("Snapshot score pillars replace the analytics read", .serialized, .mockURLSession)
struct SnapshotScorePillarsTests {
    nonisolated static let pillarRows = #"""
    [{"id":"BLOOD_PRESSURE","label":"Blutdruck","value":82,"reason":null,"reasonCode":null},
     {"id":"SLEEP","label":"Schlaf","value":null,"reason":"Nicht erfasst","reasonCode":"not_tracked"},
     {"id":"WELLBEING","label":"Wohlbefinden","value":null,"reason":"Zählt nach deinem letzten Check-in nicht mit","reasonCode":"crisis_signposting"},
     {"id":"LIPIDS","label":"Blutfette","value":null,"reason":"Diese Säule wird derzeit nicht berücksichtigt","reasonCode":"brand_new_code"},
     {"id":7}]
    """#

    nonisolated static func snapshot(pillars: Bool) -> String {
        let extra = pillars ? #","pillars":\#(pillarRows)"# : ""
        return #"{"data":{"healthScore":{"score":74,"band":"green","delta":3,"composition":["BLOOD_PRESSURE"]\#(extra)}}}"#
    }

    private func analyticsReads(pillars: Bool) async -> (count: Int, store: HealthScoreStore) {
        let counter = Counter()
        MockURLProtocol.install { req in
            let path = req.url!.path
            if path == "/api/analytics" { counter.bump() }
            let body = path == "/api/dashboard/snapshot"
                ? Self.snapshot(pillars: pillars)
                : #"{"data":{"healthScore":{"pillars":[{"id":"BLOOD_PRESSURE","result":{"status":"ok","value":{"score":80}}}]}}}"#
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        let api = APIClient(
            environment: AppEnvironment(
                baseURL: URL(string: "https://pillars-\(pillars).healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "1.7.0",
                buildNumber: "1"
            ),
            keychain: keychain,
            sessionConfiguration: .mock()
        )
        let store = HealthScoreStore(repo: AnalyticsRepository(api: api))
        await store.load()
        await store.loadPillars()
        await store.loadPillars(force: true)
        return (counter.value, store)
    }

    @Test("a snapshot with pillars: no /api/analytics read, the values and reasons from the snapshot")
    func snapshotPillarsNeedNoAnalytics() async throws {
        let (reads, store) = await analyticsReads(pillars: true)
        #expect(reads == 0)
        let report = try #require(store.pillarReport)
        #expect(report.pillars.map(\.id) == [.bloodPressure, .sleep, .wellbeing, .lipids], "a broken row is dropped")
        #expect(InsightsHealthScoreContent.pillarValue(.bloodPressure, in: report) != nil)
        #expect(InsightsHealthScoreContent.pillarTitle(.bloodPressure, in: report) == "Blutdruck")
        #expect(store.pillarError == nil)
    }

    @Test("without pillars the analytics read stays, under its freshness gate")
    func olderSnapshotKeepsTheAnalyticsRead() async {
        let (reads, store) = await analyticsReads(pillars: false)
        #expect(reads == 2, "one read, one forced retry")
        #expect(store.pillarReport?.pillars.first?.score == 80)
    }

    @Test("the safety line and an unknown code read as the server words them")
    func crisisLineAndUnknownCode() throws {
        let rows = try JSONDecoder().decode(
            HealthScore.self,
            from: Data(#"{"score":74,"band":"green","delta":3,"pillars":\#(Self.pillarRows)}"#.utf8)
        ).pillars
        let report = try HealthScorePillarReport(snapshot: #require(rows))
        #expect(report.safetyPillars == [.wellbeing])
        #expect(report.safetyRows.first?.reasonText == "Zählt nach deinem letzten Check-in nicht mit")
        #expect(InsightsHealthScoreContent.withheldLine(report) == String(localized: "insights.healthScore.crisisWithheld"))
        #expect(report.reasonLines == [
            "Schlaf: Nicht erfasst",
            "Blutfette: Diese Säule wird derzeit nicht berücksichtigt"
        ], "the safety pillar stands in its own line, an unknown code shows its sentence")
    }

    @Test("update path: a score cached before 1.50 decodes without pillars and round-trips with them")
    func cacheRoundTrip() throws {
        let old = try JSONDecoder().decode(HealthScore.self, from: Data(#"{"score":70,"band":"green","delta":null}"#.utf8))
        #expect(old.pillars == nil)
        let fresh = try JSONDecoder().decode(
            HealthScore.self,
            from: Data(#"{"score":74,"band":"green","delta":3,"pillars":\#(Self.pillarRows)}"#.utf8)
        )
        let again = try JSONDecoder().decode(HealthScore.self, from: JSONEncoder().encode(fresh))
        #expect(again.pillars == fresh.pillars)
        #expect(again.pillars?.count == 4)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}
