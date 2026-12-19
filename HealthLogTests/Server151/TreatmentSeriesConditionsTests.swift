import Foundation
@testable import HealthLog
import Testing

/// **Server 1.51 (#239)**: a treatment series links several conditions,
/// behind `care.treatment-series-conditions`. With the key the app sends
/// `episodeIds` and reads `conditions`; without it (1.50) everything stays on
/// `episodeId` / `condition`. Never both keys in one body.
@Suite("Server 1.51: treatment series conditions")
struct TreatmentSeriesConditionsTests {
    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder.hlDefault.encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func decode(_ text: String) throws -> TreatmentSeriesDTO {
        try JSONDecoder.hlDefault.decode(TreatmentSeriesDTO.self, from: Data(text.utf8))
    }

    /// A 1.51 read: three conditions in link order, the second redacted.
    static let withConditions = #"""
    {"id":"ser_1","title":"Physio","status":"ACTIVE",
     "conditions":[
       {"id":"ep_2","label":"Hüfte rechts","date":"2026-10-01","redacted":false},
       {"id":"ep_9","label":null,"date":null,"redacted":true},
       {"id":"ep_1","label":"Knie links","date":"2026-10-30","redacted":false}
     ],
     "condition":{"id":"ep_2","label":"Hüfte rechts","date":"2026-10-01","redacted":false}}
    """#

    /// A 1.50 read: one `condition`, no `conditions`.
    static let conditionOnly = #"""
    {"id":"ser_1","title":"Physio","status":"ACTIVE",
     "condition":{"id":"ep_1","label":"Knie links","date":"2026-10-30","redacted":false}}
    """#

    // MARK: - Decode

    @Test("conditions decode in server order with date and redaction; condition stays the first")
    func decodesConditions() throws {
        let series = try decode(Self.withConditions)
        #expect(series.conditions.map(\.id) == ["ep_2", "ep_9", "ep_1"])
        #expect(series.conditions[0].date == "2026-10-01")
        #expect(series.conditions[1].redacted)
        #expect(series.conditions.compactMap(\.visibleLabel) == ["Hüfte rechts", "Knie links"])
        #expect(series.condition?.id == "ep_2")
    }

    @Test("an older server's lone condition becomes the one entry of conditions")
    func decodesConditionOnly() throws {
        let series = try decode(Self.conditionOnly)
        #expect(series.conditions == [SeriesLinkedCondition(id: "ep_1", label: "Knie links", date: "2026-10-30")])
        #expect(series.condition?.id == "ep_1")
    }

    @Test("conditions alone (after 1.52 drops condition) still names the first")
    func decodesConditionsOnly() throws {
        let series = try decode(#"""
        {"id":"ser_1","status":"ACTIVE","conditions":[{"id":"ep_3","label":"Rücken","date":null,"redacted":false},
         {"label":"no id"}]}
        """#)
        // One unreadable entry drops alone.
        #expect(series.conditions.map(\.id) == ["ep_3"])
        #expect(series.condition?.id == "ep_3")
    }

    @Test("neither key, or null for both: no condition at all")
    func decodesNone() throws {
        #expect(try decode(#"{"id":"ser_1","status":"ACTIVE"}"#).conditions.isEmpty)
        let nulls = try decode(#"{"id":"ser_1","status":"ACTIVE","conditions":[],"condition":null}"#)
        #expect(nulls.conditions.isEmpty)
        #expect(nulls.condition == nil)
    }

    // MARK: - Request bodies

    @Test("create with the key sends episodeIds in chosen order, never episodeId")
    func createWithKey() throws {
        var draft = TreatmentSeriesDraft()
        draft.title = "Physio"
        draft.toggleCondition("ep_2")
        draft.toggleCondition("ep_1")
        draft.episodeId = "ep_stale"
        let body = try json(draft.createBody(multipleConditions: true))
        #expect(body["episodeIds"] as? [String] == ["ep_2", "ep_1"])
        #expect(body["episodeId"] == nil)
    }

    @Test("create with the key and no condition sends neither key")
    func createWithKeyEmpty() throws {
        var draft = TreatmentSeriesDraft()
        draft.title = "Physio"
        let body = try json(draft.createBody(multipleConditions: true))
        #expect(body["episodeIds"] == nil)
        #expect(body["episodeId"] == nil)
    }

    @Test("create without the key sends episodeId, never episodeIds")
    func createWithoutKey() throws {
        var draft = TreatmentSeriesDraft()
        draft.title = "Physio"
        draft.episodeId = "ep_1"
        draft.episodeIds = ["ep_1", "ep_2"]
        let body = try json(draft.createBody(multipleConditions: false))
        #expect(body["episodeId"] as? String == "ep_1")
        #expect(body["episodeIds"] == nil)
    }

    @Test("an edit that leaves the conditions alone sends no condition key, with or without the key")
    func patchUntouched() throws {
        let original = try decode(Self.withConditions)
        var draft = TreatmentSeriesDraft(editing: original)
        draft.title = "Physio neu"
        for multiple in [true, false] {
            let body = try json(draft.patch(against: original, multipleConditions: multiple))
            #expect(Set(body.keys) == ["title"])
        }
    }

    @Test("with the key a changed set goes whole as episodeIds; removing all sends []")
    func patchWithKey() throws {
        let original = try decode(Self.withConditions)
        var draft = TreatmentSeriesDraft(editing: original)
        draft.toggleCondition("ep_1")
        draft.toggleCondition("ep_5")
        let body = try json(draft.patch(against: original, multipleConditions: true))
        #expect(Set(body.keys) == ["episodeIds"])
        // The redacted one the person cannot see stays linked.
        #expect(body["episodeIds"] as? [String] == ["ep_2", "ep_9", "ep_5"])
        draft.episodeIds = []
        let cleared = try json(draft.patch(against: original, multipleConditions: true))
        #expect(cleared["episodeIds"] as? [String] == [])
        #expect(cleared["episodeId"] == nil)
    }

    @Test("without the key a changed condition goes as episodeId, null to drop it")
    func patchWithoutKey() throws {
        let original = try decode(Self.conditionOnly)
        var draft = TreatmentSeriesDraft(editing: original)
        draft.episodeId = nil
        let body = try json(draft.patch(against: original, multipleConditions: false))
        #expect(Set(body.keys) == ["episodeId"])
        #expect(body["episodeId"] is NSNull)
    }

    @Test("the set holds at most 100, the server's cap")
    func toggleCap() {
        var draft = TreatmentSeriesDraft()
        for index in 0 ..< 105 {
            draft.toggleCondition("ep_\(index)")
        }
        #expect(draft.episodeIds.count == TreatmentSeriesDraft.conditionLimit)
        draft.toggleCondition("ep_0")
        #expect(!draft.episodeIds.contains("ep_0"))
    }

    // MARK: - Refusal

    @Test("treatment_series.condition-not-found is recognised; other refusals are not")
    func conditionNotFound() {
        #expect(TreatmentSeriesRefusal.isConditionNotFound(
            HLError.server(status: 404, code: "treatment_series.condition-not-found", message: "Condition not found")
        ))
        #expect(!TreatmentSeriesRefusal.isConditionNotFound(
            HLError.server(status: 404, code: "treatment_series.practitioner-not-found", message: "x")
        ))
        #expect(!TreatmentSeriesRefusal.isConditionNotFound(
            HLError.server(status: 422, code: "treatment_series.condition-not-found", message: "x")
        ))
        #expect(!TreatmentSeriesRefusal.isConditionNotFound(HLError.offline))
    }

    // MARK: - Update path

    @Test("update path: keys stored by an older build or an older server keep the one-condition form")
    func featureKeyGate() throws {
        let name = "series-conditions-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        // Nothing probed yet: closed.
        #expect(!ServerFeatureKeys.isOpen(.treatmentSeriesConditions, defaults: defaults))
        // A list stored before this build (1.50 server): closed.
        defaults.set("daily.morning\nmeasurements.series-kinds", forKey: ServerFeatureKeys.defaultsKey)
        #expect(!ServerFeatureKeys.isOpen(.treatmentSeriesConditions, defaults: defaults))
        // The 1.51 answer opens it.
        ServerFeatureKeys.record(["daily.morning", "care.treatment-series-conditions"], defaults: defaults)
        #expect(ServerFeatureKeys.isOpen(.treatmentSeriesConditions, defaults: defaults))
        // A downgrade closes it again.
        ServerFeatureKeys.record(["daily.morning"], defaults: defaults)
        #expect(!ServerFeatureKeys.isOpen(.treatmentSeriesConditions, defaults: defaults))
    }

    @Test("update path: a series read from 1.50, edited once the key is there, sends nothing for untouched conditions")
    func oldReadNewServer() throws {
        let original = try decode(Self.conditionOnly)
        var draft = TreatmentSeriesDraft(editing: original)
        #expect(draft.episodeIds == ["ep_1"])
        #expect(draft.patch(against: original, multipleConditions: true).isEmpty)
        draft.toggleCondition("ep_2")
        let body = try json(draft.patch(against: original, multipleConditions: true))
        #expect(body["episodeIds"] as? [String] == ["ep_1", "ep_2"])
        #expect(body["episodeId"] == nil)
    }

    @Test("a series built in code with only condition carries it in conditions")
    func memberwiseFallback() {
        let series = TreatmentSeriesDTO(
            id: "ser_1",
            title: "Physio",
            plannedSessions: 6,
            startsOn: "2026-11-02",
            status: .active,
            sessions: nil,
            condition: SeriesLinkedCondition(id: "ep_1", label: "Knie")
        )
        #expect(series.conditions.map(\.id) == ["ep_1"])
    }
}
