import Foundation
@testable import HealthLog
import Testing

/// **Server 1.50 B (#195)**: treatment series against the OpenAPI shapes
/// of `release/v1.50.0`, and the update path against 1.49, where nothing of it
/// exists and nothing of it may show.
@Suite("Server 1.50 B: treatment series contract")
struct TreatmentSeriesContractTests {
    // MARK: - Payloads

    static let listPayload = Data(#"""
    {"series":[
      {"id":"ser_1","title":"Physiotherapie, linkes Knie","kind":"THERAPY","plannedSessions":6,
       "startsOn":"2026-11-02","validUntil":"2026-12-31","endedOn":null,"status":"ACTIVE",
       "sessions":{"done":3,"booked":1,"cancelled":1,"remaining":3},
       "firstSessionAt":"2026-11-03T08:00:00.000Z","lastSessionAt":"2026-11-20T08:00:00.000Z",
       "nextSessionAt":"2026-11-27T08:00:00.000Z",
       "prescriber":{"id":"pr_1","name":"Dr. Weber","specialty":"Orthopädie","practice":null,"location":null,
                     "phone":null,"note":null,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"},
       "performer":{"id":"pr_2","name":"Praxis Bewegung","specialty":null,"practice":null,"location":null,
                    "phone":null,"note":null,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"},
       "condition":{"id":"ep_1","label":"Knie links","date":"2026-10-30","redacted":false},
       "note":"Rezept 0815","createdAt":"2026-11-02T10:00:00Z","updatedAt":"2026-11-20T10:00:00Z"},
      {"id":"ser_2","title":null,"kind":"THERAPY","plannedSessions":null,"startsOn":"2026-09-01",
       "validUntil":null,"endedOn":"2026-10-01","status":"COMPLETED",
       "sessions":{"done":8,"booked":0,"cancelled":0,"remaining":null},
       "firstSessionAt":null,"lastSessionAt":null,"nextSessionAt":null,"prescriber":null,"performer":null,
       "condition":{"id":"ep_9","label":null,"date":null,"redacted":true},"note":null,
       "createdAt":"2026-09-01T10:00:00Z","updatedAt":"2026-10-01T10:00:00Z"},
      {"id":"ser_3","title":"Neu","status":"PAUSED","sessions":{"done":0,"booked":0,"cancelled":0,"remaining":4}}
    ]}
    """#.utf8)

    @Test("the list decodes every field the server resolves, a null title and an unknown status included")
    func decodesList() throws {
        let list = try JSONDecoder.hlDefault.decode(TreatmentSeriesList.self, from: Self.listPayload)
        #expect(list.series.map(\.id) == ["ser_1", "ser_2", "ser_3"])
        let first = list.series[0]
        #expect(first.status == .active)
        #expect(first.sessions == TreatmentSeriesSessions(done: 3, booked: 1, cancelled: 1, remaining: 3))
        #expect(first.plannedSessions == 6)
        #expect(first.validUntil == "2026-12-31")
        #expect(first.nextSessionAt != nil)
        #expect(first.prescriber?.displayName == "Dr. Weber")
        #expect(first.performer?.id == "pr_2")
        #expect(first.condition == SeriesLinkedCondition(id: "ep_1", label: "Knie links", date: "2026-10-30"))
        #expect(first.conditions.map(\.id) == ["ep_1"])
        #expect(first.isOpen)
        let second = list.series[1]
        #expect(second.title == nil)
        #expect(second.status == .completed)
        #expect(second.sessions?.remaining == nil)
        #expect(second.condition?.redacted == true)
        #expect(!second.isOpen)
        #expect(list.series[2].status == .unknown("PAUSED"))
    }

    @Test("a series row this build cannot read drops alone")
    func lenientList() throws {
        let data = Data(#"{"series":[{"title":"no id"},{"id":"ser_ok","status":"PLANNED"}]}"#.utf8)
        let list = try JSONDecoder.hlDefault.decode(TreatmentSeriesList.self, from: data)
        #expect(list.series.map(\.id) == ["ser_ok"])
        #expect(list.series[0].status == .planned)
    }

    @Test("the detail read carries its sessions with their numbers, oldest first")
    func decodesDetailVisits() throws {
        let data = Data(#"""
        {"id":"ser_1","title":"Physio","status":"ACTIVE","plannedSessions":6,
         "sessions":{"done":1,"booked":1,"cancelled":1,"remaining":5},
         "visits":[
          {"id":"enc_1","occurredAt":"2026-11-03T08:00:00Z","status":"DONE",
           "series":{"id":"ser_1","title":"Physio","sessionNumber":1,"plannedSessions":6}},
          {"id":"enc_2","occurredAt":"2026-11-10T08:00:00Z","status":"CANCELLED",
           "series":{"id":"ser_1","title":"Physio","sessionNumber":null,"plannedSessions":6}},
          {"id":"enc_3","occurredAt":"2026-11-27T08:00:00Z","status":"PLANNED",
           "series":{"id":"ser_1","title":"Physio","sessionNumber":2,"plannedSessions":6}}
         ]}
        """#.utf8)
        let series = try JSONDecoder.hlDefault.decode(TreatmentSeriesDTO.self, from: data)
        #expect(series.visits.map(\.id) == ["enc_1", "enc_2", "enc_3"])
        #expect(series.visits.map { $0.series?.sessionNumber } == [1, nil, 2])
    }

    // MARK: - Encounter.series and the update path from 1.49

    @Test("Encounter.series: a ref, null, or (server 1.49) no key at all")
    func encounterSeries() throws {
        let data = Data(#"""
        {"upcoming":[
          {"id":"enc_a","occurredAt":"2026-11-27T08:00:00Z","status":"PLANNED",
           "series":{"id":"ser_1","title":"Physio","sessionNumber":3,"plannedSessions":6}},
          {"id":"enc_b","occurredAt":"2026-11-28T08:00:00Z","status":"PLANNED","series":null},
          {"id":"enc_c","occurredAt":"2026-11-29T08:00:00Z","status":"PLANNED"},
          {"id":"enc_d","occurredAt":"2026-11-30T08:00:00Z","status":"PLANNED","series":{"title":"broken"}}
        ]}
        """#.utf8)
        let rows = try JSONDecoder.hlDefault.decode(UpcomingEncounters.self, from: data).upcoming
        #expect(rows.count == 4)
        #expect(rows[0].series == EncounterSeriesRef(id: "ser_1", title: "Physio", sessionNumber: 3, plannedSessions: 6))
        #expect(rows[1].series == nil)
        #expect(rows[2].series == nil)
        // A malformed ref costs the ref, never the visit.
        #expect(rows[3].series == nil)
    }

    // MARK: - Writes

    private func json(_ value: some Encodable) throws -> [String: Any] {
        let data = try JSONEncoder.hlDefault.encode(value)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test("a new series sends the form; open-ended is an explicit null")
    func createBody() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let today = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 9)))
        var draft = TreatmentSeriesDraft(today: today, calendar: calendar)
        draft.title = "  Physio  "
        draft.plannedSessions = nil
        draft.validUntil = calendar.date(byAdding: .day, value: 30, to: draft.startsOn)
        draft.performerId = "pr_2"
        let body = try json(draft.createBody(calendar: calendar))
        #expect(body["title"] as? String == "Physio")
        #expect(body["kind"] as? String == "THERAPY")
        #expect(body["plannedSessions"] is NSNull)
        #expect(body["startsOn"] as? String == "2026-11-24")
        #expect(body["validUntil"] as? String == "2026-12-24")
        #expect(body["performerId"] as? String == "pr_2")
        #expect(body["prescriberId"] == nil)
        #expect(body["note"] == nil)
        #expect(body["endedOn"] == nil)
    }

    @Test("an edit sends only what changed; clearing sends null")
    func patchBody() throws {
        let list = try JSONDecoder.hlDefault.decode(TreatmentSeriesList.self, from: Self.listPayload)
        let original = list.series[0]
        var draft = TreatmentSeriesDraft(editing: original)
        #expect(draft.patch(against: original).isEmpty)
        draft.plannedSessions = 8
        draft.validUntil = nil
        draft.prescriberId = nil
        let body = try json(draft.patch(against: original))
        #expect(Set(body.keys) == ["plannedSessions", "validUntil", "prescriberId"])
        #expect(body["plannedSessions"] as? Int == 8)
        #expect(body["validUntil"] is NSNull)
        #expect(body["prescriberId"] is NSNull)
    }

    @Test("ending sets endedOn to today, reopening clears it")
    func endBody() throws {
        let ended = try json(TreatmentSeriesDraft.endBody(ended: true))
        #expect((ended["endedOn"] as? String)?.count == 10)
        let reopened = try json(TreatmentSeriesDraft.endBody(ended: false))
        #expect(Set(reopened.keys) == ["endedOn"])
        #expect(reopened["endedOn"] is NSNull)
    }

    @Test("a visit edit: choosing no series sends seriesId null, nothing else")
    func visitPatch() throws {
        let visit = EncounterDTO(
            id: "enc_a",
            occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
            status: "PLANNED",
            series: EncounterSeriesRef(id: "ser_1", title: "Physio", sessionNumber: 3, plannedSessions: 6)
        )
        var draft = SeriesVisitDraft(editing: visit)
        #expect(draft.patch(against: visit).isEmpty)
        draft.seriesId = nil
        let body = try json(draft.patch(against: visit))
        #expect(Set(body.keys) == ["seriesId"])
        #expect(body["seriesId"] is NSNull)
        draft.seriesId = "ser_2"
        draft.status = "DONE"
        let moved = try json(draft.patch(against: visit))
        #expect(moved["seriesId"] as? String == "ser_2")
        #expect(moved["status"] as? String == "DONE")
    }

    @Test("a new session is booked ahead or filed as done, in the series' kind")
    func visitCreate() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ahead = SeriesVisitDraft(newIn: "ser_1", at: now.addingTimeInterval(3600), now: now)
        #expect(ahead.status == "PLANNED")
        let past = SeriesVisitDraft(newIn: "ser_1", at: now.addingTimeInterval(-3600), now: now)
        #expect(past.status == "DONE")
        let body = try json(ahead.createBody(kind: "THERAPY"))
        #expect(body["seriesId"] as? String == "ser_1")
        #expect(body["kind"] as? String == "THERAPY")
        #expect(body["occurredAt"] is String)
        // Without a series the key is left out: 1.49 refuses unknown keys.
        let plain = try json(SeriesVisitDraft(newIn: nil, at: now, now: now).createBody(kind: nil))
        #expect(plain["seriesId"] == nil)
        #expect(plain["kind"] == nil)
    }

    @Test("encounter.series-not-found is recognised; other 404s are not")
    func seriesNotFound() {
        #expect(TreatmentSeriesRefusal.isSeriesNotFound(
            HLError.server(status: 404, code: "encounter.series-not-found", message: "Treatment series not found")
        ))
        #expect(!TreatmentSeriesRefusal.isSeriesNotFound(
            HLError.server(status: 404, code: "encounter.practitioner-not-found", message: "x")
        ))
        #expect(!TreatmentSeriesRefusal.isSeriesNotFound(HLError.server(status: 422, code: "encounter.series-not-found", message: "x")))
    }

    // MARK: - Capability

    private func defaults() throws -> UserDefaults {
        let name = "series-cap-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("unknown is closed; a 200 opens, a 404 closes, anything else keeps")
    func capability() throws {
        let defaults = try defaults()
        #expect(!TreatmentSeriesCapability.isAvailable(defaults: defaults))
        TreatmentSeriesCapability.record(.available, defaults: defaults)
        #expect(TreatmentSeriesCapability.isAvailable(defaults: defaults))
        TreatmentSeriesCapability.record(TreatmentSeriesCapability.Probe(error: HLError.offline), defaults: defaults)
        #expect(TreatmentSeriesCapability.isAvailable(defaults: defaults))
        TreatmentSeriesCapability.record(
            TreatmentSeriesCapability.Probe(error: HLError.server(status: 404, code: nil, message: "Not Found")),
            defaults: defaults
        )
        #expect(!TreatmentSeriesCapability.isAvailable(defaults: defaults))
        #expect(TreatmentSeriesCapability.Probe(error: HLError.server(status: 403, code: nil, message: "x")) == .inconclusive)
    }

    @Test("update path: a server upgrade (1.49 to 1.50) forgets the 404 learned on 1.49")
    func upgradeForgets() throws {
        let defaults = try defaults()
        TreatmentSeriesCapability.noteServerVersion("1.49.0", defaults: defaults)
        TreatmentSeriesCapability.record(.absent, defaults: defaults)
        TreatmentSeriesCapability.noteServerVersion("1.49.0", defaults: defaults)
        #expect(defaults.string(forKey: TreatmentSeriesCapability.defaultsKey) == "0")
        TreatmentSeriesCapability.noteServerVersion("1.50.0", defaults: defaults)
        #expect(defaults.string(forKey: TreatmentSeriesCapability.defaultsKey) == nil)
        TreatmentSeriesCapability.record(.available, defaults: defaults)
        TreatmentSeriesCapability.forget(defaults: defaults)
        #expect(!TreatmentSeriesCapability.isAvailable(defaults: defaults))
    }

    @Test("the list read is the probe: 200 opens, the 1.49 404 closes and still throws")
    func repositoryProbe() async throws {
        // The repository gets its own handle on the suite, so the test reads
        // the same storage without sharing a non-Sendable object with an actor.
        let name = "series-probe-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let api = ScriptedDocumentsAPI()
        let repository = try TreatmentSeriesRepository(api: api, defaults: #require(UserDefaults(suiteName: name)))
        api.route = { _, path, _ in
            #expect(path == "/api/treatment-series")
            return try JSONDecoder.hlDefault.decode(TreatmentSeriesList.self, from: Self.listPayload)
        }
        let rows = try await repository.list()
        #expect(rows.count == 3)
        #expect(TreatmentSeriesCapability.isAvailable(defaults: defaults))
        api.route = { _, _, _ in throw HLError.server(status: 404, code: nil, message: "Not Found") }
        await #expect(throws: HLError.self) { try await repository.list() }
        #expect(!TreatmentSeriesCapability.isAvailable(defaults: defaults))
    }

    @Test("the section hides on a 404 and keeps a held list on any other failure")
    @MainActor
    func listModel() async {
        let rows = [TreatmentSeriesDTO(
            id: "ser_1",
            title: "Physio",
            plannedSessions: 6,
            startsOn: "2026-11-02",
            status: .active,
            sessions: nil
        )]
        let held = TreatmentSeriesListModel.Phase.loaded(rows)
        #expect(TreatmentSeriesListModel.phase(after: HLError.server(status: 404, code: nil, message: ""), holding: held) == .hidden)
        #expect(TreatmentSeriesListModel.phase(after: HLError.offline, holding: held) == held)
        #expect(TreatmentSeriesListModel.phase(after: HLError.offline, holding: .hidden) == .hidden)
        let model = TreatmentSeriesListModel(fetch: { throw HLError.server(status: 404, code: nil, message: "") })
        await model.load()
        #expect(model.phase == .hidden)
    }

    // MARK: - Status presentation (#229)

    @Test("an expired series reads and looks exactly like a completed one: neutral, 'Completed'")
    func expiredShowsAsCompleted() {
        // The wire is unchanged: EXPIRED still decodes as its own case.
        #expect(TreatmentSeriesStatus(raw: "EXPIRED") == .expired)
        let completed = TreatmentSeriesWording.status(.completed)
        #expect(completed != nil)
        #expect(TreatmentSeriesWording.status(.expired) == completed)
        #expect(TreatmentSeriesWording.tone(.expired) == .neutral)
        #expect(TreatmentSeriesWording.tone(.completed) == .neutral)
        #expect(TreatmentSeriesWording.tone(.active) == .info)
        #expect(TreatmentSeriesWording.status(.unknown("PAUSED")) == nil)
    }

    // MARK: - Push path

    @Test("/checkups?series=<id> names the series; a tampered id opens plain Vorsorge")
    func pushPath() {
        #expect(DeepLinkRoute.fromPushPath("/checkups?series=ser_1") == .checkupsSeries(id: "ser_1"))
        #expect(DeepLinkRoute.fromPushPath("/care?series=ser_1") == .checkupsSeries(id: "ser_1"))
        #expect(DeepLinkRoute.fromPushPath("/checkups?series=..%2Fx") == .checkups)
        #expect(DeepLinkRoute.fromPushPath("/checkups?series=") == .checkups)
        #expect(DeepLinkRoute.fromPushPath("/checkups?visit=enc_7") == .checkupsVisit(id: "enc_7"))
    }
}
