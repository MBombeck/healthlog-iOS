import Foundation
@testable import HealthLog
import SwiftData
import Testing

// swiftlint:disable force_unwrapping file_length type_body_length

/// The vaccinations (HealthLog#2057): the wire contract of
/// `/api/vaccinations`, the batch expiry of server 1.51, optimistic writes
/// with their way back, a server or a grant without the route, a switched-off
/// module, the cache an older build left behind, sign-out and the demo.
@Suite("Vaccinations", .serialized, .mockURLSession)
@MainActor
struct VaccinationsTests {
    /// A server 1.50 answer as `toVaccinationDTO` and the list route build it:
    /// every key of the schema, `null` included, `meta` from the list cap. No
    /// batch expiry key: that server has no such field. The third row has no
    /// id and must be left out without failing the list.
    nonisolated static let listJSON = #"""
    {"data":{"vaccinations":[
      {"id":"vac_flu","occurredAt":"2026-10-14T12:00:00.000Z","antigenSlug":"influenza","vaccineName":"Vaxigrip Tetra",
       "doseNumber":null,"seriesDoses":null,"lotNumber":"FL4821","site":"LEFT_ARM",
       "catalogEntry":{"slug":"influenza","atc":"J07BB02","category":"standard60"},
       "customVaccineId":null,"customVaccine":null,
       "series":[{"antigen":"influenza","position":4,"total":null,"booster":false}],
       "practitioner":{"id":"p1","name":"Dr. Brandt","specialty":"Allgemeinmedizin","practice":"Hausarztpraxis Lindenstraße",
         "location":null,"phone":null,"note":null,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-01T00:00:00.000Z"},
       "encounter":null,"reminderId":"rem_1","note":"Arm einen Tag schmerzhaft.\nSonst gut.",
       "createdAt":"2026-10-14T15:00:00.000Z","updatedAt":"2026-10-14T15:00:00.000Z"},
      {"id":"vac_old","occurredAt":"1987-05-02T00:00:00.000Z","antigenSlug":null,"vaccineName":"Tetanol",
       "doseNumber":2,"seriesDoses":3,"lotNumber":null,"site":"SOMEWHERE_NEW","catalogEntry":null,
       "customVaccineId":"cv1","customVaccine":{"id":"cv1","name":"Mein Reiseimpfstoff","components":["typhoid"],
         "typicalSeriesDoses":null,"boosterIntervalMonths":null,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-01T00:00:00.000Z"},
       "series":[],"practitioner":null,"encounter":null,"reminderId":null,"note":null,
       "createdAt":"2026-02-01T10:00:00.000Z","updatedAt":"2026-02-01T10:00:00.000Z"},
      {"occurredAt":"2020-01-01T12:00:00.000Z","antigenSlug":"mmr"}
    ],"renewals":null},"error":null,"meta":{"truncated":false,"limit":300}}
    """#

    /// The same flu dose from a 1.51 server: the batch expiry next to the lot.
    nonisolated static func dose151(expiry: String?) -> String {
        let value = expiry.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"vac_new","occurredAt":"2026-12-01","antigenSlug":"tdap","vaccineName":null,"doseNumber":null,"#
            + #""seriesDoses":null,"lotNumber":"AB12","lotExpiresOn":\#(value),"site":null,"catalogEntry":{"slug":"tdap","atc":"J07AJ52","category":"standard"},"#
            + #""customVaccineId":null,"customVaccine":null,"series":[{"antigen":"tetanus","position":4,"total":3,"booster":true}],"#
            + #""practitioner":null,"encounter":null,"reminderId":null,"note":null,"createdAt":"x","updatedAt":"x"}"#
    }

    private struct StubReach: ReachabilityProviding, @unchecked Sendable {
        let online: Bool
        var isOnlineStream: AsyncStream<Bool> {
            get async {
                AsyncStream { c in
                    c.yield(online)
                    c.finish()
                }
            }
        }

        func isCurrentlyOnline() async -> Bool {
            online
        }
    }

    /// One request as the fake server saw it.
    private struct Request {
        let method: String
        let path: String
        let body: [String: Any]
        let idempotencyKey: String?
    }

    /// Every request the fake server saw.
    private final class Seen: @unchecked Sendable {
        var requests: [Request] = []
        var writes: Int {
            requests.filter { $0.method != "GET" }.count
        }
    }

    private static func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func store() -> VaccinationsStore {
        VaccinationsStore(repository: VaccinationsRepository(api: makeAPI()), writesAllowed: { true })
    }

    /// The fake server: `GET` answers the list, every write answers `write`.
    @discardableResult
    private static func serve(write: (status: Int, body: String) = (200, "{}"), list: String = listJSON) -> Seen {
        let seen = Seen()
        MockURLProtocol.install { req in
            let body = (try? JSONSerialization.jsonObject(with: Self.body(of: req))) as? [String: Any] ?? [:]
            seen.requests.append(Request(
                method: req.httpMethod ?? "GET", path: req.url?.path ?? "", body: body,
                idempotencyKey: req.value(forHTTPHeaderField: "Idempotency-Key")
            ))
            let (status, text) = req.httpMethod == "GET" ? (200, list) : write
            return (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(text.utf8))
        }
        return seen
    }

    /// URLProtocol moves `httpBody` onto `httpBodyStream`; re-materialize either.
    private nonisolated static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    private static func answer(_ status: Int, _ body: String) {
        MockURLProtocol.install { req in
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }
    }

    private static func loaded() async -> VaccinationsStore {
        serve()
        let store = store()
        await store.load()
        return store
    }

    // MARK: - Wire contract

    @Test("the server's list decodes: vaccine, day, lot, site, practice, series, note; a row without id is left out")
    func decodesServerAnswer() async throws {
        Self.serve()
        let doses = try await VaccinationsRepository(api: Self.makeAPI()).list().vaccinations
        #expect(doses.map(\.id) == ["vac_flu", "vac_old"])
        let flu = try #require(doses.first)
        #expect(flu.antigenSlug == "influenza")
        #expect(flu.catalogSlug == "influenza")
        #expect(flu.vaccineName == "Vaxigrip Tetra")
        #expect(flu.lotNumber == "FL4821")
        #expect(flu.site == .leftArm)
        #expect(flu.dayKey == "2026-10-14")
        #expect(flu.series == [Vaccination.SeriesPosition(antigen: "influenza", position: 4, total: nil, booster: false)])
        #expect(flu.practitioner?.displayName == "Dr. Brandt", "the name leads, as on the web")
        #expect(flu.note == "Arm einen Tag schmerzhaft.\nSonst gut.")
        #expect(flu.lotExpiry == nil)
        #expect(flu.lotExpiryKey == nil, "a 1.50 server has no batch expiry field")
        let old = try #require(doses.last)
        #expect(old.site == nil, "an unknown site reads as none")
        #expect(old.customVaccine == Vaccination.CustomVaccineRef(id: "cv1", name: "Mein Reiseimpfstoff", components: ["typhoid"]))
        #expect(old.doseNumber == 2)
        #expect(old.seriesDoses == 3)
        #expect(old.dayKey == "1987-05-02")
    }

    @Test("an empty or older answer decodes to no doses")
    func decodesEmptyShapes() throws {
        for raw in [#"{}"#, #"{"vaccinations":[]}"#, #"{"vaccinations":null,"renewals":"x"}"#] {
            let list = try JSONDecoder.hlDefault.decode(VaccinationList.self, from: Data(raw.utf8))
            #expect(list.vaccinations.isEmpty, "\(raw)")
        }
    }

    @Test("server 1.51: the batch expiry is read when present, and its key is known even when null")
    func decodesLotExpiry() throws {
        let with = try JSONDecoder.hlDefault.decode(Vaccination.self, from: Data(Self.dose151(expiry: "2027-08-31").utf8))
        #expect(with.lotExpiry == "2027-08-31")
        #expect(with.lotExpiryKey == "lotExpiresOn")
        #expect(VaccinationsPresentation.lotExpiry(with) != nil)
        let without = try JSONDecoder.hlDefault.decode(Vaccination.self, from: Data(Self.dose151(expiry: nil).utf8))
        #expect(without.lotExpiry == nil)
        #expect(without.lotExpiryKey == "lotExpiresOn", "the key is there, so the server takes the field")
        #expect(VaccinationsPresentation.lotExpiry(without) == nil, "nothing is shown without a value")
        #expect(VaccinationsPresentation.seriesText(without) == String(localized: "vaccinations.series.booster"))
    }

    @Test("the doses survive the round trip through the cache encoding, expiry key included")
    func cacheRoundTrip() throws {
        let dose151 = try JSONDecoder.hlDefault.decode(Vaccination.self, from: Data(Self.dose151(expiry: nil).utf8))
        let list = VaccinationList(vaccinations: [
            Vaccination(
                id: "a",
                occurredAt: "2026-10-14T12:00:00.000Z",
                antigenSlug: "influenza",
                lotNumber: "L1",
                site: .nasal,
                practitioner: .init(id: "p", name: "Dr. A"),
                note: "x\ny",
                lotExpiry: "2027-01-31"
            ),
            dose151
        ])
        let data = try JSONEncoder.hlDefault.encode(list)
        let back = try JSONDecoder.hlDefault.decode(VaccinationList.self, from: data)
        #expect(back == list)
        #expect(back.vaccinations.last?.lotExpiryKey == "lotExpiresOn")
    }

    // MARK: - Batch expiry: when the field is offered

    @Test("the expiry field is offered when a dose carries the key or, with no dose to tell, on server 1.51")
    func lotExpiryWriteKey() throws {
        let old = Vaccination(id: "o", occurredAt: "2026-01-01")
        let new = try JSONDecoder.hlDefault.decode(Vaccination.self, from: Data(Self.dose151(expiry: nil).utf8))
        #expect(VaccinationLotExpiry.writeKey(observed: [new, old], serverVersion: "1.50.0") == "lotExpiresOn")
        #expect(
            VaccinationLotExpiry.writeKey(observed: [old], serverVersion: "1.51.0") == nil,
            "doses without the key: the server does not have it"
        )
        #expect(VaccinationLotExpiry.writeKey(observed: [], serverVersion: "1.51.0") == "lotExpiresOn")
        #expect(VaccinationLotExpiry.writeKey(observed: [], serverVersion: "1.50.1") == nil)
        #expect(VaccinationLotExpiry.writeKey(observed: [], serverVersion: nil) == nil)
    }

    @Test("without the field nothing about the expiry is sent; with it, only a change goes out")
    func lotExpiryInBodies() throws {
        let utc = Self.utc
        var draft = VaccinationDraft(dose: nil, calendar: utc, now: Self.noon("2026-12-12"))
        draft.choice = .catalog("influenza")
        draft.lotExpiry = Self.noon("2027-06-30")
        let without = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            #require(draft.createBody(expiryKey: nil, calendar: utc, dateOnly: true))
        )) as? [String: Any]
        #expect(without?.keys.contains("lotExpiresOn") == false)
        let with = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            #require(draft.createBody(expiryKey: "lotExpiresOn", calendar: utc, dateOnly: true))
        )) as? [String: Any]
        #expect(with?["lotExpiresOn"] as? String == "2027-06-30")
        #expect(with?["occurredAt"] as? String == "2026-12-12")

        let dose = try JSONDecoder.hlDefault.decode(Vaccination.self, from: Data(Self.dose151(expiry: "2027-08-31").utf8))
        var edit = VaccinationDraft(dose: dose, calendar: utc)
        let untouched = try #require(edit.patch(for: dose, expiryKey: "lotExpiresOn", calendar: utc))
        #expect(untouched.isEmpty)
        edit.lotExpiry = nil
        let cleared = try JSONSerialization.jsonObject(with: JSONEncoder().encode(
            #require(edit.patch(for: dose, expiryKey: "lotExpiresOn", calendar: utc))
        )) as? [String: Any]
        #expect(cleared?.keys.sorted() == ["lotExpiresOn"])
        #expect(cleared?["lotExpiresOn"] is NSNull)
    }

    // MARK: - Writes

    @Test("logging a dose posts the day and the fields, keyed for a retry, and the server's dose replaces the preview")
    func createPosts() async throws {
        let store = await Self.loaded()
        let seen = Self.serve(write: (201, #"{"data":\#(Self.dose151(expiry: nil)),"error":null}"#))
        var draft = VaccinationDraft(dose: nil, calendar: Self.utc, now: Self.noon("2026-12-01"))
        draft.choice = .catalog("tdap")
        draft.lotNumber = "  AB12 "
        draft.doseNumber = 4
        draft.note = "\n"
        let body = try #require(draft.createBody(expiryKey: nil, calendar: Self.utc, dateOnly: true))
        let preview = draft.preview(of: nil, id: "pending-1", customVaccines: [], practitioners: [], expiryKey: nil, calendar: Self.utc)
        let key = IdempotencyKey()
        let created = await store.create(body, preview: preview, idempotencyKey: key)
        #expect(created?.id == "vac_new")
        #expect(store.vaccinations.map(\.id) == ["vac_new", "vac_flu", "vac_old"])
        #expect(store.vaccination(id: "pending-1") == nil)
        let post = try #require(seen.requests.first { $0.method == "POST" })
        #expect(post.path == "/api/vaccinations")
        #expect(post.idempotencyKey?.isEmpty == false)
        #expect(post.body["occurredAt"] as? String == "2026-12-01")
        #expect(post.body["antigenSlug"] as? String == "tdap")
        #expect(post.body["lotNumber"] as? String == "AB12")
        #expect(post.body["doseNumber"] as? Int == 4)
        #expect(post.body["note"] == nil, "an empty note is left out")
        #expect(store.lastError == nil)
    }

    @Test("a refused dose leaves the list as it was and names the reason")
    func createRefused() async {
        let store = await Self.loaded()
        Self.serve(write: (422, #"{"data":null,"error":"name the vaccine","meta":{"errorCode":"vaccination.identity-required"}}"#))
        let draft = VaccinationDraft(dose: nil)
        var body = VaccinationCreate(occurredAt: "2026-12-01")
        body.vaccineName = "x"
        let before = store.vaccinations
        let created = await store.create(
            body,
            preview: draft.preview(of: nil, id: "pending-2", customVaccines: [], practitioners: [], expiryKey: nil),
            idempotencyKey: IdempotencyKey()
        )
        #expect(created == nil)
        #expect(store.vaccinations == before)
        #expect(store.lastError == String(localized: "vaccinations.form.identityHint"))
    }

    @Test("a validation refusal of the body reads as could not be saved, not as the raw server text")
    func createInvalid() async {
        let store = await Self.loaded()
        Self.serve(write: (
            422,
            #"{"data":null,"error":"occurredAt: must not be in the future","meta":{"errorCode":"vaccination.invalid"}}"#
        ))
        let created = await store.create(
            VaccinationCreate(occurredAt: "2099-01-01"),
            preview: Vaccination(id: "pending-3", occurredAt: "2099-01-01"),
            idempotencyKey: IdempotencyKey()
        )
        #expect(created == nil)
        #expect(store.vaccination(id: "pending-3") == nil)
        #expect(store.lastError == String(localized: "vaccinations.saveFailed"))
    }

    @Test("an edit sends only what changed, a cleared field as null, and shows the server's answer")
    func updatePatches() async throws {
        let store = await Self.loaded()
        let flu = try #require(store.vaccination(id: "vac_flu"))
        let answer = #"{"data":{"id":"vac_flu","occurredAt":"2026-10-14T12:00:00.000Z","antigenSlug":"influenza","lotNumber":"FL9999"},"error":null}"#
        let seen = Self.serve(write: (200, answer))
        var draft = VaccinationDraft(dose: flu, calendar: Self.utc)
        draft.lotNumber = "FL9999"
        draft.site = nil
        let patch = try #require(draft.patch(for: flu, expiryKey: nil, calendar: Self.utc))
        let updated = await store.update(flu, patch, preview: draft.preview(
            of: flu, id: flu.id, customVaccines: [], practitioners: [], expiryKey: nil, calendar: Self.utc
        ))
        #expect(updated?.lotNumber == "FL9999")
        #expect(store.vaccination(id: "vac_flu")?.lotNumber == "FL9999")
        let sent = try #require(seen.requests.first { $0.method == "PATCH" })
        #expect(sent.path == "/api/vaccinations/vac_flu")
        #expect(sent.body.keys.sorted() == ["lotNumber", "site"])
        #expect(sent.body["lotNumber"] as? String == "FL9999")
        #expect(sent.body["site"] is NSNull)
    }

    @Test("a refused edit brings the dose back as it was")
    func updateRefused() async throws {
        let store = await Self.loaded()
        let flu = try #require(store.vaccination(id: "vac_flu"))
        Self.serve(write: (422, #"{"data":null,"error":"invalid","meta":{"errorCode":"vaccination.invalid"}}"#))
        var draft = VaccinationDraft(dose: flu)
        draft.lotNumber = "X"
        let patch = try #require(draft.patch(for: flu, expiryKey: nil))
        let updated = await store.update(flu, patch, preview: draft.preview(
            of: flu, id: flu.id, customVaccines: [], practitioners: [], expiryKey: nil
        ))
        #expect(updated == nil)
        #expect(store.vaccination(id: "vac_flu") == flu)
        #expect(store.lastError == String(localized: "vaccinations.saveFailed"))
    }

    @Test("an unchanged edit sends nothing")
    func updateEmpty() async throws {
        let store = await Self.loaded()
        let flu = try #require(store.vaccination(id: "vac_flu"))
        let seen = Self.serve()
        let patch = try #require(VaccinationDraft(dose: flu).patch(for: flu, expiryKey: nil))
        #expect(patch.isEmpty)
        #expect(await store.update(flu, patch, preview: flu) == flu)
        #expect(seen.writes == 0)
    }

    @Test("switching from a catalogue vaccine to an own one clears the slug and names the definition")
    func changeIdentity() throws {
        let flu = Vaccination(id: "a", occurredAt: "2026-10-14", antigenSlug: "influenza")
        var draft = VaccinationDraft(dose: flu)
        draft.choice = .custom("cv1")
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(#require(draft.patch(for: flu, expiryKey: nil))))
            as? [String: Any]
        #expect(body?["antigenSlug"] is NSNull)
        #expect(body?["customVaccineId"] as? String == "cv1")
        draft.choice = .none
        #expect(!draft.canSave, "no vaccine named")
        #expect(draft.patch(for: flu, expiryKey: nil) == nil)
        draft.vaccineName = "Impfpass Zeile 3"
        #expect(draft.canSave)
    }

    @Test("delete removes the dose; a refusal brings it back; a dose already gone counts as deleted")
    func deletes() async throws {
        let store = await Self.loaded()
        let flu = try #require(store.vaccination(id: "vac_flu"))
        let old = try #require(store.vaccination(id: "vac_old"))
        Self.serve(write: (422, #"{"data":null,"error":"refused"}"#))
        #expect(await store.delete(flu) == false)
        #expect(store.vaccinations.map(\.id) == ["vac_flu", "vac_old"])
        #expect(store.lastError != nil)
        let seen = Self.serve(write: (200, #"{"data":{"deleted":true},"error":null}"#))
        #expect(await store.delete(flu))
        #expect(store.vaccinations.map(\.id) == ["vac_old"])
        #expect(seen.requests.contains { $0.method == "DELETE" && $0.path == "/api/vaccinations/vac_flu" })
        Self.serve(write: (404, #"{"data":null,"error":"Vaccination not found"}"#))
        #expect(await store.delete(old))
        #expect(store.isEmpty)
    }

    @Test("the demo blocks every write before anything changes or goes out")
    func demoBlocksWrites() async throws {
        Self.serve()
        let store = VaccinationsStore(repository: VaccinationsRepository(api: Self.makeAPI()), writesAllowed: { false })
        await store.load()
        let seen = Self.serve()
        let flu = try #require(store.vaccination(id: "vac_flu"))
        let before = store.vaccinations
        #expect(await store.create(VaccinationCreate(occurredAt: "2026-12-01"), preview: flu, idempotencyKey: IdempotencyKey()) == nil)
        var draft = VaccinationDraft(dose: flu)
        draft.lotNumber = "X"
        let patch = try #require(draft.patch(for: flu, expiryKey: nil))
        #expect(await store.update(flu, patch, preview: flu) == nil)
        #expect(await store.delete(flu) == false)
        #expect(store.vaccinations == before)
        #expect(seen.writes == 0)
    }

    // MARK: - Hidden without the route or the module

    @Test("404 and 403 hide the area: no error, the row goes", arguments: [404, 403])
    func missingRouteHides(status: Int) async {
        Self.answer(status, #"{"data":null,"error":"Not found"}"#)
        let store = Self.store()
        await store.load()
        #expect(store.isRouteMissing)
        #expect(store.lastError == nil, "a missing route is not an error")
        #expect(store.hasLoaded)
        #expect(store.isEmpty)
        #expect(!VaccinationsAvailability.isAvailable(moduleEnabled: true, serverVersion: "1.50.0", routeMissing: store.isRouteMissing))
        Self.serve()
        await store.load()
        #expect(!store.isRouteMissing)
    }

    @Test("a switched-off module, or a server older than the module, never shows the area")
    func availability() {
        #expect(!VaccinationsAvailability.isAvailable(moduleEnabled: false, serverVersion: "1.50.0", routeMissing: false))
        #expect(!VaccinationsAvailability.isAvailable(moduleEnabled: true, serverVersion: "1.37.9", routeMissing: false))
        #expect(VaccinationsAvailability.isAvailable(moduleEnabled: true, serverVersion: "1.38.0", routeMissing: false))
        #expect(VaccinationsAvailability.isAvailable(moduleEnabled: true, serverVersion: nil, routeMissing: false))
        #expect(!VaccinationsAvailability.isAvailable(moduleEnabled: true, serverVersion: nil, routeMissing: true))
        #expect(!ModuleKey.withoutAppSurface.contains(.vaccinations), "the switch is offered in the app")
    }

    @Test("a transport failure is an error, not a hidden area")
    func failureIsError() async {
        Self.answer(422, #"{"data":null,"error":"invalid"}"#)
        let store = Self.store()
        await store.load()
        #expect(!store.isRouteMissing)
        #expect(store.lastError != nil)
        #expect(!store.hasLoaded)
    }

    // MARK: - Update path and sign-out

    @Test("a cache an older build filled, without vaccinations, reads the list from the network without error")
    func cacheWithoutVaccinations() async throws {
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let swr = SWRCoordinator(cache: cache, reachability: StubReach(online: true))
        _ = try await swr.fetchCachingFirst(.visits, decoding: VisitList.self) { VisitList() }
        await swr.drainPendingWrites()
        #expect(await cache.read(.vaccinations, as: VaccinationList.self) == nil)
        nonisolated(unsafe) var calls = 0
        MockURLProtocol.install { req in
            if req.targets("/api/vaccinations") { calls += 1 }
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(Self.listJSON.utf8))
        }
        let store = VaccinationsStore(repository: VaccinationsRepository(api: Self.makeAPI(), swr: swr), writesAllowed: { true })
        await store.load()
        #expect(calls == 1)
        #expect(store.lastError == nil)
        #expect(store.vaccinations.count == 2)
        await swr.drainPendingWrites()
        await store.load()
        #expect(calls == 1, "the second open within the TTL serves the cache")
        #expect(store.vaccinations.count == 2)
    }

    @Test("sign-out forgets the doses and the missing route")
    func logoutClears() {
        let store = Self.store()
        store.seedForTesting([Vaccination(id: "v", occurredAt: "2026-01-01", lotNumber: "PHI", note: "PHI")])
        #expect(!store.isEmpty)
        store.clearOnLogout()
        #expect(store.isEmpty)
        #expect(!store.hasLoaded)
        #expect(!store.isRouteMissing)
        #expect(store.lastError == nil)
    }

    // MARK: - Words

    @Test("the title: catalogue name, else own vaccine, else own words; the series from the server's values")
    func wording() {
        let catalog = Vaccination(id: "1", occurredAt: "2026-01-01", antigenSlug: "influenza", vaccineName: "Vaxigrip")
        #expect(VaccinationsPresentation.title(catalog) == String(localized: "vaccinations.catalog.influenza"))
        #expect(VaccinationsPresentation.ownWording(catalog) == "Vaxigrip")
        let own = Vaccination(id: "2", occurredAt: "2026-01-01", customVaccine: .init(id: "c", name: "Reise"))
        #expect(VaccinationsPresentation.title(own) == "Reise")
        let words = Vaccination(id: "3", occurredAt: "2026-01-01", antigenSlug: "future-slug", vaccineName: " Tetanol ")
        #expect(VaccinationsPresentation.title(words) == "Tetanol")
        #expect(VaccinationsPresentation.title(Vaccination(id: "4", occurredAt: "2026-01-01")) == String(localized: "vaccinations.unnamed"))
        let ofTotal = Vaccination(id: "5", occurredAt: "2026-01-01", series: [.init(position: 2, total: 3)])
        #expect(VaccinationsPresentation.seriesText(ofTotal) == String(localized: "vaccinations.series.ofTotal \(2) \(3)"))
        let typed = Vaccination(id: "6", occurredAt: "2026-01-01", doseNumber: 2)
        #expect(VaccinationsPresentation.seriesText(typed) == String(localized: "vaccinations.series.doseN \(2)"))
        #expect(VaccinationsPresentation.seriesText(Vaccination(id: "7", occurredAt: "2026-01-01")) == nil)
    }

    @Test("every catalogue slug has a name, and the groups run newest year first")
    func catalogueAndGroups() {
        #expect(VaccineCatalog.slugs.count == 37)
        #expect(VaccineCatalog.slugs.allSatisfy { VaccineCatalog.name($0) != nil })
        let doses = VaccinationsStore.sorted([
            Vaccination(id: "a", occurredAt: "2019-03-01"),
            Vaccination(id: "b", occurredAt: "2026-10-14T12:00:00.000Z"),
            Vaccination(id: "c", occurredAt: "2026-01-02"),
            Vaccination(id: "b", occurredAt: "2026-10-14T12:00:00.000Z")
        ])
        #expect(doses.map(\.id) == ["b", "c", "a"])
        #expect(VaccinationsPresentation.yearGroups(doses).map(\.year) == ["2026", "2019"])
    }

    // MARK: - Helpers

    private nonisolated static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private nonisolated static func noon(_ day: String) -> Date {
        CalendarDate.localDay(day, calendar: utc)!
    }
}
