import Foundation
@testable import HealthLog
import Synchronization
import Testing

/// Server 1.51 names the parts of a report (`share.labels`,
/// `share.groups[].label`, contract `berichtsteile-namen.md`). The app's own
/// name comes first, then the server's, then the id as words: a part is never
/// hidden, because it would be shared all the same.
@Suite("Server 1.51: names of the report parts")
struct ReportPartNamesTests {
    private static func share(_ json: String) throws -> ServerCapabilities.Share {
        try JSONDecoder.hlDefault.decode(ServerCapabilities.self, from: Data(#"{"share":\#(json)}"#.utf8)).share
    }

    @Test("the server's example: a name for every part and group, the ids as before")
    func example() throws {
        let share = try Contract151.answer("newnames/meta-capabilities.get-de", as: ServerCapabilities.self).share
        #expect(share.leaves.count == 146)
        #expect(Set(share.labels.keys) == share.leafVocabulary)
        #expect(share.labels["MEDICATION_LIST"] == "Medikamentenliste")
        #expect(share.groupDescriptors.count == 14 && share.groupDescriptors.allSatisfy { $0.label != nil })
        #expect(share.groupDescriptors.flatMap(\.leaves).count == 146)
        // A part only the server names reads in its words.
        #expect(ReportLeafDisplay.label(for: "SURGICAL_HISTORY", labels: share.labels) == "Operationen und Eingriffe")
        // No part falls back to its id, and the two pressures read apart.
        let shown = share.leaves.map { ReportLeafDisplay.label(for: $0, labels: share.labels) }
        #expect(ReportLeafDisplay.label(for: "BLOOD_PRESSURE_SYS") != ReportLeafDisplay.label(for: "BLOOD_PRESSURE_DIA"))
        #expect(!shown.contains { $0.contains("_") || $0.hasPrefix("report.leaf") })
    }

    @Test("own name first, then the server's, then the id as words")
    func order() {
        let labels = ["WEIGHT": "Server weight", "NEW_PART": "Neuer Teil"]
        #expect(ReportLeafDisplay.label(for: "WEIGHT", labels: labels) == MetricKind.weight.displayName)
        #expect(ReportLeafDisplay.label(for: "NEW_PART", labels: labels) == "Neuer Teil")
        #expect(ReportLeafDisplay.label(for: "NEW_PART") == "New part")
    }

    @Test("a missing, empty or broken labels costs a name, never the page", arguments: [
        "", #","labels":null"#, #","labels":{}"#, #","labels":[]"#, #","labels":"x""#,
        #","labels":{"NEW_PART":7}"#, #","labels":{"NEW_PART":"  "}"#, #","labels":{"NEW_PART":null}"#
    ])
    func tolerant(_ labels: String) throws {
        let share = try Self
            .share(#"{"selectionVersion":2,"groups":[{"id":"vitals","label":3,"leaves":["NEW_PART"]}],"leaves":["NEW_PART"]\#(labels)}"#)
        #expect(share.hasSelectionVocabulary && share.leaves == ["NEW_PART"])
        #expect(share.groupDescriptors.map(\.leaves) == [["NEW_PART"]] && share.groupDescriptors.first?.label == nil)
        #expect(ReportLeafDisplay.label(for: "NEW_PART", labels: share.labels) == "New part")
    }

    @Test("one broken name leaves the others")
    func oneBrokenName() throws {
        let share = try Self.share(#"{"selectionVersion":2,"leaves":["A","B"],"labels":{"A":1,"B":"Beta"}}"#)
        #expect(share.labels == ["B": "Beta"])
    }

    @Test("a part of the sleep score the app cannot name reads the server's label")
    func sleepPart() throws {
        let json = #"[{"key":"efficiency","value":80,"weight":0.5,"label":"Server"},{"key":"nap","value":70,"weight":0.5,"label":"Nickerchen"}]"#
        let parts = try JSONDecoder.hlDefault.decode([DerivedMetricDTO.Contributor].self, from: Data(json.utf8))
        let dto = DerivedMetricDTO(
            metric: "SLEEP_SCORE", status: "ok", value: .init(score: 75, subScores: parts),
            coverage: .init(requiredInputs: 5, presentInputs: 2, historyDays: 14, missing: []), confidence: nil,
            provenance: .init(inputs: [], source: "DAY", windowDays: 14, computedAt: Date()), reason: nil
        )
        #expect(ScoreDetailModel.derived(dto, assessment: nil).rows.map(\.label) == [String(localized: "Efficiency"), "Nickerchen"])
    }
}

/// The sharing surface with a server that offers and names a part of its own.
@Suite("Server 1.51: a new report part on the sharing surface", .serialized, .mockURLSession)
@MainActor
struct ReportPartSharingTests {
    @Test("a new part is offered by name, never picked beforehand, and named when it goes")
    func newPart() async throws {
        let url = try #require(URL(string: "https://test.healthlog.local"))
        let api = APIClient(
            environment: AppEnvironment(baseURL: url, bundleID: "dev.healthlog.app", appVersion: "1.8.0", buildNumber: "1"),
            keychain: InMemoryKeychain(), sessionConfiguration: .mock()
        )
        let profile = Mutex("null")
        MockURLProtocol.install { req in
            let isCapabilities = req.url?.path == "/api/meta/capabilities"
            let data = isCapabilities
                ? #"{"share":{"selectionVersion":2,"groups":[],"leaves":["WEIGHT","NEW_PART"],"labels":{"NEW_PART":"Neuer Teil"}}}"#
                : #"{"profile":\#(profile.withLock(\.self))}"#
            let http = HTTPURLResponse(url: req.url ?? url, statusCode: 200, httpVersion: nil, headerFields: nil) ?? HTTPURLResponse()
            return (http, Data(#"{"data":\#(data),"error":null}"#.utf8))
        }
        func makeStore() async -> ReportSelectionStore {
            let store = ReportSelectionStore(
                capabilities: ServerCapabilitiesRepository(api: api), profiles: ReportSelectionRepository(api: api)
            )
            await store.loadIfNeeded()
            return store
        }

        let first = await makeStore()
        #expect(first.vocabulary == ["WEIGHT", "NEW_PART"] && first.labels["NEW_PART"] == "Neuer Teil")
        #expect(first.chosen.isEmpty)

        profile.withLock { $0 = #"{"v":2,"leaves":["WEIGHT","OLD_PART"],"format":"pdf","rangeDays":90,"includeCharts":true}"# }
        let saved = await makeStore()
        #expect(saved.chosen == ["WEIGHT"] && saved.droppedLeaves == ["OLD_PART"])
        let notice = try #require(saved.notice)
        #expect(UnifiedSharingCopy.noticeText(notice, profile: saved).hasSuffix("\nOld part"))
    }
}
