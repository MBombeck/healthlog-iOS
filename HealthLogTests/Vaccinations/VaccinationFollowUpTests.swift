import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The follow-ups of a dose (#292): the booster reminder, the undo of a
/// delete, the documents filed against it and the record's own vaccines.
@Suite("Vaccination follow-ups", .serialized, .mockURLSession)
@MainActor
struct VaccinationFollowUpTests {
    private struct Request {
        let method: String
        let path: String
        let body: [String: Any]
    }

    /// Every request the fake server saw, and its answer per path.
    private final class Server: @unchecked Sendable {
        var requests: [Request] = []
        var answers: [String: (status: Int, body: String)] = [:]

        func request(_ method: String, _ path: String) -> Request? {
            requests.first { $0.method == method && $0.path == path }
        }

        func count(_ method: String, _ path: String) -> Int {
            requests.count { $0.method == method && $0.path == path }
        }
    }

    private nonisolated static let flu = #"{"id":"flu","occurredAt":"2026-10-14T12:00:00.000Z","antigenSlug":"influenza"}"#
    private nonisolated static let document = #"{"id":"doc1","label":"Impfpass Seite 3","date":"2026-10-14","redacted":false}"#
    private nonisolated static let hidden = #"{"id":"doc2","label":null,"date":null,"redacted":true}"#

    private nonisolated static func list(renewals: String) -> String {
        #"{"data":{"vaccinations":[\#(flu)],"renewals":\#(renewals)},"error":null}"#
    }

    private nonisolated static func detail(_ documents: String) -> String {
        #"{"data":{"id":"flu","occurredAt":"2026-10-14T12:00:00.000Z","antigenSlug":"influenza","documents":[\#(documents)]},"error":null}"#
    }

    private static func serve(_ answers: [String: (status: Int, body: String)]) -> Server {
        let server = Server()
        server.answers = answers
        MockURLProtocol.install { req in
            let method = req.httpMethod ?? "GET"
            let path = req.url?.path ?? ""
            let body = (try? JSONSerialization.jsonObject(with: Self.body(of: req))) as? [String: Any] ?? [:]
            server.requests.append(Request(method: method, path: path, body: body))
            let (status, text) = server.answers["\(method) \(path)"] ?? (404, #"{"data":null,"error":"Not found"}"#)
            return (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(text.utf8))
        }
        return server
    }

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

    private static func store(undo: UndoCoordinator? = nil, writesAllowed: Bool = true) -> VaccinationsStore {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return VaccinationsStore(repository: VaccinationsRepository(api: api), undo: undo, writesAllowed: { writesAllowed })
    }

    // MARK: - Undo

    @Test("a deleted dose can be brought back with its documents from the undo hint")
    func undoRestores() async throws {
        let server = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "DELETE /api/vaccinations/flu": (200, #"{"data":{"deleted":true},"error":null}"#),
            "POST /api/vaccinations/flu/restore": (200, Self.detail(Self.document))
        ])
        let undo = UndoCoordinator()
        let store = Self.store(undo: undo)
        await store.load()
        let dose = try #require(store.vaccination(id: "flu"))
        #expect(await store.delete(dose))
        #expect(store.isEmpty)
        #expect(undo.current?.message == String(localized: "vaccinations.deleted"))
        await undo.current?.undo()
        #expect(server.count("POST", "/api/vaccinations/flu/restore") == 1)
        #expect(store.vaccinations.map(\.id) == ["flu"])
        #expect(store.documents["flu"]?.map(\.id) == ["doc1"])
        #expect(store.lastError == nil)
    }

    @Test("a refused delete offers no undo, and an undo after signing out does nothing")
    func undoGuards() async throws {
        let server = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "DELETE /api/vaccinations/flu": (422, #"{"data":null,"error":"refused"}"#)
        ])
        let undo = UndoCoordinator()
        let store = Self.store(undo: undo)
        await store.load()
        let dose = try #require(store.vaccination(id: "flu"))
        #expect(await store.delete(dose) == false)
        #expect(undo.current == nil)
        server.answers["DELETE /api/vaccinations/flu"] = (200, #"{"data":{"deleted":true},"error":null}"#)
        #expect(await store.delete(dose))
        store.clearOnLogout()
        await undo.current?.undo()
        #expect(server.count("POST", "/api/vaccinations/flu/restore") == 0)
        #expect(store.isEmpty)
    }

    // MARK: - Booster

    @Test("the form offers the catalogue's interval, and nothing where there is none")
    func offers() {
        func offer(_ slug: String) -> VaccinationBoosterOffer? {
            .resolve(slug: slug, custom: nil, renewals: [])
        }
        #expect(offer("tdap") == VaccinationBoosterOffer(antigen: "tetanus", months: 120))
        #expect(offer("influenza")?.months == 12)
        #expect(offer("fsme")?.months == 60)
        #expect(offer("mmr") == nil)
        #expect(offer("pertussis") == nil)
        #expect(offer("a-newer-slug") == nil)
        #expect(VaccinationBoosterOffer.resolve(slug: nil, custom: nil, renewals: []) == nil, "free text names no antigen")
    }

    @Test("an own vaccine brings its own interval; without one it is not offered")
    func ownOffer() {
        let own = Vaccination.CustomVaccineRef(id: "cv", name: "Dukoral", components: ["cholera"], boosterIntervalMonths: 18)
        let plain = Vaccination.CustomVaccineRef(id: "cv", name: "Dukoral", components: ["cholera"])
        #expect(VaccinationBoosterOffer.resolve(slug: nil, custom: own, renewals: [])
            == VaccinationBoosterOffer(antigen: "cholera", months: 18))
        #expect(VaccinationBoosterOffer.resolve(slug: nil, custom: plain, renewals: []) == nil)
        #expect(VaccinationBoosterOffer.monthChoices(including: 18) == [6, 12, 18, 24, 36, 60, 120])
        #expect(VaccinationBoosterOffer.monthChoices(including: 12) == [6, 12, 24, 36, 60, 120])
    }

    @Test("a planned booster is not offered again, nor where the plans are held back")
    func plannedIsNotOffered() {
        let planned = [VaccinationRenewal(antigen: "tetanus", dueAt: "2030-01-01T08:00:00.000Z")]
        #expect(VaccinationBoosterOffer.resolve(slug: "td", custom: nil, renewals: planned) == nil)
        #expect(VaccinationBoosterOffer.resolve(slug: "fsme", custom: nil, renewals: planned) != nil)
        #expect(VaccinationBoosterOffer.resolve(slug: "fsme", custom: nil, renewals: nil) == nil)
    }

    @Test("the planned day stands on the newest dose of its antigen only")
    func renewalOnNewest() {
        let planned = [VaccinationRenewal(antigen: "tetanus", dueAt: "2030-01-01T08:00:00.000Z")]
        let new = Vaccination(id: "new", occurredAt: "2020-01-01", antigenSlug: "tdap")
        let old = Vaccination(id: "old", occurredAt: "2010-01-01", antigenSlug: "td")
        let other = Vaccination(id: "other", occurredAt: "2021-01-01", antigenSlug: "mmr")
        let doses = [other, new, old]
        #expect(VaccinationBoosterOffer.renewal(for: new, in: planned, doses: doses) == planned[0])
        #expect(VaccinationBoosterOffer.renewal(for: old, in: planned, doses: doses) == nil)
        #expect(VaccinationBoosterOffer.renewal(for: other, in: planned, doses: doses) == nil)
        #expect(VaccinationBoosterOffer.renewal(for: new, in: nil, doses: doses) == nil)
    }

    @Test("renewals: null stays apart from none, a server without the key has none, and the cache keeps it")
    func renewalsOnTheWire() throws {
        func decode(_ json: String) throws -> VaccinationList {
            try JSONDecoder.hlDefault.decode(VaccinationList.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"vaccinations":[],"renewals":null}"#).renewals == nil)
        #expect(try decode(#"{"vaccinations":[]}"#).renewals == [])
        let full =
            try decode(
                #"{"vaccinations":[],"renewals":[{"antigen":"fsme","reminderId":"r","dueAt":"2030-01-01T08:00:00.000Z","daysUntil":9,"state":"dueSoon"},{"x":1}]}"#
            )
        #expect(full.renewals?.map(\.antigen) == ["fsme"])
        for value in [full, VaccinationList(renewals: nil), VaccinationList()] {
            #expect(try JSONDecoder.hlDefault.decode(VaccinationList.self, from: JSONEncoder.hlDefault.encode(value)) == value)
        }
    }

    @Test("planning sends the interval and the name, then reads the plan back")
    func planBooster() async throws {
        let server = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "POST /api/vaccinations/flu/booster": (201, #"{"data":{"reminder":{"id":"r1"},"minted":true},"error":null}"#)
        ])
        let store = Self.store()
        await store.load()
        let dose = try #require(store.vaccination(id: "flu"))
        server.answers["GET /api/vaccinations"] = (
            200,
            Self
                .list(
                    renewals: #"[{"antigen":"influenza","reminderId":"r1","dueAt":"2027-10-14T07:00:00.000Z","daysUntil":300,"state":"current"}]"#
                )
        )
        #expect(await store.planBooster(for: dose, VaccinationBoosterPlan(intervalMonths: 12, label: " Grippe Auffrischung ")))
        let sent = try #require(server.request("POST", "/api/vaccinations/flu/booster"))
        #expect(sent.body["intervalMonths"] as? Int == 12)
        #expect(sent.body["label"] as? String == "Grippe Auffrischung")
        #expect(sent.body.count == 2, "the antigen is the server's to read")
        #expect(store.renewals?.map(\.antigen) == ["influenza"])
    }

    @Test("a refused reminder keeps the dose and says what to do")
    func planRefused() async throws {
        _ = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "POST /api/vaccinations/flu/booster": (422, #"{"data":null,"error":"no antigen"}"#)
        ])
        let store = Self.store()
        await store.load()
        let dose = try #require(store.vaccination(id: "flu"))
        #expect(await store.planBooster(for: dose, VaccinationBoosterPlan(intervalMonths: 12, label: "x")) == false)
        #expect(store.vaccinations.map(\.id) == ["flu"])
        #expect(store.lastError == String(localized: "vaccinations.booster.failed"))
    }

    @Test(
        "the interval reads as years where it is whole years",
        arguments: [(120, "10 Jahre"), (12, "1 Jahr"), (6, "6 Monate"), (18, "18 Monate")]
    )
    func intervalWords(months: Int, words: String) {
        #expect(VaccinationsPresentation.interval(months: months, locale: Locale(identifier: "de_DE")) == words)
    }

    // MARK: - Documents

    @Test("a dose's documents are read on its page; a hidden one is not shown but stays filed")
    func readsDocuments() async throws {
        _ = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "GET /api/vaccinations/flu": (200, Self.detail(Self.document + "," + Self.hidden))
        ])
        let store = Self.store()
        await store.load()
        #expect(store.documents["flu"] == nil, "the list does not carry them")
        #expect(await store.refresh(id: "flu") == .read)
        let documents = try #require(store.documents["flu"])
        #expect(documents.map(\.id) == ["doc1", "doc2"])
        #expect(VaccinationsPresentation.files(documents).map(\.id) == ["doc1"])
        #expect(VaccinationsPresentation.files(nil).isEmpty)
    }

    @Test("the links go out only when known and changed")
    func documentPatch() throws {
        let dose = Vaccination(id: "flu", occurredAt: "2026-10-14", antigenSlug: "influenza")
        var draft = VaccinationDraft(dose: dose)
        draft.link("doc9")
        #expect(try #require(draft.patch(for: dose, expiryKey: nil)).documentIds == nil, "unknown links are left alone")
        #expect(try #require(draft.patch(for: dose, expiryKey: nil, documents: ["doc9"])).isEmpty)
        #expect(try #require(draft.patch(for: dose, expiryKey: nil, documents: ["doc1"])).documentIds == ["doc9"])
        draft.unlink("doc9")
        #expect(try #require(draft.patch(for: dose, expiryKey: nil, documents: ["doc1"])).documentIds == [])
        draft.link("a")
        draft.link("a")
        #expect(draft.createBody(expiryKey: nil)?.documentIds == ["a"])
        #expect(VaccinationDraft(dose: dose).createBody(expiryKey: nil)?.documentIds == nil)
    }

    @Test("a page uploaded from the form is filed as a vaccination on the dose's day")
    func uploadPreset() {
        let draft = DocumentUploadPreset.vaccination(day: "2026-10-14").draft(data: Data(), filename: "pass.jpg", mimeType: "image/jpeg")
        #expect(draft.kind == .vaccination)
        #expect(draft.documentDate == "2026-10-14")
        #expect(!draft.defersAIRead)
    }

    // MARK: - Own vaccines

    @Test("an own vaccine needs a name and a disease, keeps the catalogue's order and clears with null")
    func customWrite() throws {
        #expect(CustomVaccineWrite(name: "  ", components: ["cholera"], typicalSeriesDoses: nil, boosterIntervalMonths: nil) == nil)
        #expect(CustomVaccineWrite(name: "X", components: [], typicalSeriesDoses: nil, boosterIntervalMonths: nil) == nil)
        #expect(CustomVaccineWrite(name: "X", components: ["unknown"], typicalSeriesDoses: nil, boosterIntervalMonths: nil) == nil)
        let write = try #require(CustomVaccineWrite(
            name: " Dukoral ", components: ["typhoid", "cholera", "hepatitis-a"], typicalSeriesDoses: 2, boosterIntervalMonths: nil
        ))
        let sent = try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(write)) as? [String: Any])
        #expect(sent["name"] as? String == "Dukoral")
        #expect(sent["components"] as? [String] == ["hepatitis-a", "typhoid", "cholera"])
        #expect(sent["typicalSeriesDoses"] as? Int == 2)
        #expect(sent["boosterIntervalMonths"] is NSNull)
    }

    @Test("every disease of the catalogue has a name")
    func antigenNames() {
        #expect(VaccineCatalog.antigensByName().count == VaccineAntigen.slugs.count)
        #expect(VaccineAntigen.slugs.count == 28)
    }

    @Test("an own vaccine is changed and removed; a taken name says so")
    func customLifecycle() async throws {
        let own = #"{"id":"cv","name":"Dukoral","components":["cholera"],"typicalSeriesDoses":2,"boosterIntervalMonths":24}"#
        let server = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "GET /api/vaccinations/custom": (200, #"{"data":[\#(own)],"error":null}"#),
            "PATCH /api/vaccinations/custom/cv": (
                409,
                #"{"data":null,"error":"exists","meta":{"errorCode":"vaccination.custom.name-taken"}}"#
            ),
            "DELETE /api/vaccinations/custom/cv": (200, #"{"data":{"deleted":true},"error":null}"#)
        ])
        let store = Self.store()
        await store.loadCustomVaccines()
        let vaccine = try #require(store.customVaccines.first)
        #expect(vaccine.boosterIntervalMonths == 24)
        let write = try #require(CustomVaccineWrite(
            name: "Cholera oral", components: ["cholera"], typicalSeriesDoses: 2, boosterIntervalMonths: 24
        ))
        #expect(await store.saveCustomVaccine(id: "cv", write, filing: RecordFiling())
            == String(localized: "vaccinations.custom.nameTaken"))
        #expect(store.customVaccines.map(\.name) == ["Dukoral"])
        server.answers["PATCH /api/vaccinations/custom/cv"] = (
            200, #"{"data":{"id":"cv","name":"Cholera oral","components":["cholera"]},"error":null}"#
        )
        #expect(await store.saveCustomVaccine(id: "cv", write, filing: RecordFiling()) == nil)
        #expect(store.customVaccines.map(\.name) == ["Cholera oral"])
        #expect(await store.deleteCustomVaccine(vaccine) == nil)
        #expect(store.customVaccines.isEmpty)
    }

    /// The route keeps no answers by key: the name of a vaccine whose answer was
    /// lost is taken, by itself.
    @Test("an own vaccine whose answer was lost is found again and gets the new name")
    func customAnswerLost() async throws {
        let taken = (409, #"{"data":null,"error":"exists","meta":{"errorCode":"vaccination.custom.name-taken"}}"#)
        let server = Self.serve([
            "GET /api/vaccinations": (200, Self.list(renewals: "[]")),
            "GET /api/vaccinations/custom": (200, #"{"data":[],"error":null}"#),
            "POST /api/vaccinations/custom": taken,
            "PATCH /api/vaccinations/custom/cv": (200, #"{"data":{"id":"cv","name":"Dukoral","components":["cholera"]},"error":null}"#)
        ])
        let store = Self.store()
        await store.loadCustomVaccines()
        let filing = RecordFiling<CustomVaccineWrite, Vaccination.CustomVaccineRef>()
        func write(_ name: String) throws -> CustomVaccineWrite {
            try #require(CustomVaccineWrite(name: name, components: ["cholera"], typicalSeriesDoses: nil, boosterIntervalMonths: nil))
        }
        // Someone else's vaccine of that name: said so, and not held against
        // the next name.
        server.answers["GET /api/vaccinations/custom"] = (
            200, #"{"data":[{"id":"other","name":"Dukorall","components":["typhoid"]}],"error":null}"#
        )
        #expect(try await store.saveCustomVaccine(id: nil, write("Dukorall"), filing: filing)
            == String(localized: "vaccinations.custom.nameTaken"))

        // Filed, but the answer never came.
        server.answers["POST /api/vaccinations/custom"] = (503, "{}")
        #expect(try await store.saveCustomVaccine(id: nil, write("Dukral"), filing: filing) != nil)
        server.answers["POST /api/vaccinations/custom"] = taken
        server.answers["GET /api/vaccinations/custom"] = (
            200, #"{"data":[{"id":"cv","name":"Dukral","components":["cholera"]}],"error":null}"#
        )
        #expect(try await store.saveCustomVaccine(id: nil, write("Dukoral"), filing: filing) == nil)
        #expect(server.requests.last { $0.method != "GET" }?.path == "/api/vaccinations/custom/cv")
        #expect(store.customVaccines.map(\.name) == ["Dukoral"])
    }

    @Test("the demo stops the booster and the own vaccines before anything goes out")
    func demo() async throws {
        let server = Self.serve(["GET /api/vaccinations": (200, Self.list(renewals: "[]"))])
        let store = Self.store(writesAllowed: false)
        await store.load()
        let dose = try #require(store.vaccination(id: "flu"))
        let write = try #require(CustomVaccineWrite(
            name: "X",
            components: ["cholera"],
            typicalSeriesDoses: nil,
            boosterIntervalMonths: nil
        ))
        #expect(await store.planBooster(for: dose, VaccinationBoosterPlan(intervalMonths: 12, label: "x")) == false)
        #expect(await store.saveCustomVaccine(id: nil, write, filing: RecordFiling()) != nil)
        #expect(await store.deleteCustomVaccine(Vaccination.CustomVaccineRef(id: "cv", name: "X")) != nil)
        #expect(server.requests.allSatisfy { $0.method == "GET" })
        #expect(store.lastError == nil)
    }
}
