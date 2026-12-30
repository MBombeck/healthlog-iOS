import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// Life events on the timeline and the hints on its empty lanes (#288):
/// the form's dates at a day, a month or a year, what goes over the wire,
/// and which gaps the app words.
@Suite("Timeline: life events and empty lanes", .serialized, .mockURLSession)
@MainActor
struct TimelineLifeEventsTests {
    private struct Request {
        let method: String
        let path: String
        let body: [String: Any]
    }

    private final class Server: @unchecked Sendable {
        var requests: [Request] = []
        var answers: [String: (status: Int, body: String)] = [:]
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

    private static func events(writesAllowed: Bool = true) -> TimelineLifeEvents {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "0.1.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        return TimelineLifeEvents(repository: LifeEventsRepository(api: api), writesAllowed: { writesAllowed })
    }

    private static let move = LifeEvent(
        id: "le1", category: .home, startDate: "2023-09-01", endDate: nil, precision: .month, title: "Umzug", note: "Neue Wohnung"
    )

    // MARK: - The form

    @Test("a coarser precision moves both ends to its first day, and a new date stays on it")
    func alignment() {
        var draft = LifeEventDraft(day: "2023-09-14")
        draft.setEnd("2024-02-20")
        draft.setPrecision(.month)
        #expect(draft.start == "2023-09-01")
        #expect(draft.end == "2024-02-01")
        draft.setStart("2022-05-17")
        #expect(draft.start == "2022-05-01")
        draft.setPrecision(.year)
        #expect(draft.start == "2022-01-01")
        #expect(draft.end == "2024-01-01")
        #expect(LifeEventPrecision.month.aligned("not a day") == "not a day")
    }

    @Test("it needs a title and a kind, and an end not before the start")
    func canSave() {
        var draft = LifeEventDraft(day: "2023-09-14")
        #expect(!draft.canSave)
        draft.title = "  "
        draft.category = .work
        #expect(!draft.canSave)
        draft.title = "Neue Stelle"
        #expect(draft.canSave)
        draft.setEnd("2023-09-13")
        #expect(draft.endsBeforeStart)
        #expect(!draft.canSave)
        #expect(draft.createBody() == nil)
        draft.setEnd("2023-09-14")
        #expect(draft.canSave, "a period may end on its first day")
    }

    @Test("a new event sends the server's required fields and leaves the empty ones out")
    func createBody() throws {
        var draft = LifeEventDraft(day: "2023-09-14")
        draft.title = " Neue Stelle "
        draft.category = .work
        draft.note = "\n"
        draft.setPrecision(.year)
        let sent = try Self.json(#require(draft.createBody()))
        #expect(sent.keys.sorted() == ["category", "precision", "startDate", "title"])
        #expect(sent["category"] as? String == "WORK")
        #expect(sent["precision"] as? String == "YEAR")
        #expect(sent["startDate"] as? String == "2023-01-01")
        #expect(sent["title"] as? String == "Neue Stelle")
    }

    @Test("an edit sends only what changed; the dates and their precision travel together, a cleared note as null")
    func patchBody() throws {
        #expect(try #require(LifeEventDraft(Self.move).patch(for: Self.move)).isEmpty)
        var draft = LifeEventDraft(Self.move)
        draft.note = ""
        var sent = try Self.json(#require(draft.patch(for: Self.move)))
        #expect(sent.keys.sorted() == ["note"])
        #expect(sent["note"] is NSNull)
        draft = LifeEventDraft(Self.move)
        draft.setPrecision(.year)
        sent = try Self.json(#require(draft.patch(for: Self.move)))
        #expect(sent.keys.sorted() == ["endDate", "precision", "startDate"])
        #expect(sent["startDate"] as? String == "2023-01-01")
        #expect(sent["endDate"] is NSNull)
    }

    @Test("the years run from a few ahead back to 1900, a stored year outside them stays")
    func years() {
        let years = LifeEventDraft.years(including: 2023, today: "2026-12-23")
        #expect(years.first == 2031)
        #expect(years.last == 1900)
        #expect(years.count == 132)
        #expect(LifeEventDraft.years(including: 1890, today: "2026-12-23").last == 1890)
    }

    private static func json(_ write: LifeEventWrite) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: JSONEncoder.hlDefault.encode(write)) as? [String: Any])
    }

    // MARK: - On the timeline

    @Test("a mark keeps its precision and is never named more exactly than the person dated it")
    func itemPrecision() throws {
        let json = #"{"id":"le1","kind":"lifeEvent","start":"2023-09-01","end":null,"open":false,"precision":"MONTH","startKnown":true,"label":"Umzug","sub":"HOME","href":null,"group":null}"#
        let item = try JSONDecoder.hlDefault.decode(TimelineItem.self, from: Data(json.utf8))
        #expect(item.precision == .month)
        #expect(item.precision.text(item.start) == HLDateFormat.monthYear(TimelineDay.date(TimelineDay.number(
            year: 2023,
            month: 9,
            day: 1
        ))))
        #expect(LifeEventPrecision.year.text("2019-01-01") == "2019")
        let older = #"{"id":"v","kind":"visit","start":"2023-09-01","label":"Hausarzt"}"#
        #expect(try JSONDecoder.hlDefault.decode(TimelineItem.self, from: Data(older.utf8)).precision == .day)
    }

    @Test("an event whose title cannot be read is named by its kind")
    func unreadableTitle() {
        let wording = TimelineWording(read: nil, units: UnitPreferences())
        let item = TimelineItem(id: "x", kind: .lifeEvent, start: "2023-09-01", label: "", sub: "LOSS")
        #expect(wording.words(item) == LifeEventCategory.loss.label)
        let named = TimelineItem(id: "x", kind: .lifeEvent, start: "2023-09-01", label: "Umzug", sub: "HOME")
        #expect(wording.words(named) == "Umzug")
    }

    // MARK: - Read and write

    @Test("the list keeps what it can read; a kind it does not know asks for one again")
    func decodes() async throws {
        _ = Self.serve(["GET /api/life-events": (200, #"""
        {"data":{"events":[
          {"id":"le1","category":"HOME","startDate":"2023-09-01","endDate":null,"precision":"MONTH","title":"Umzug","note":"Neue Wohnung","createdAt":"x","updatedAt":"x"},
          {"id":"le2","category":"TRAVEL","startDate":"2024-01-01","endDate":"2024-02-01","precision":"MONTH","title":null,"note":null},
          {"id":"le3","category":"HOME","precision":"DECADE"}
        ]},"error":null}
        """#)])
        let events = Self.events()
        #expect(await events.event(id: "le1") == Self.move)
        let unknown = try #require(await events.event(id: "le2"))
        #expect(unknown.category == nil)
        #expect(!LifeEventDraft(unknown).canSave)
        #expect(await events.event(id: "le3") == nil)
        #expect(await events.event(id: "gone") == nil)
    }

    @Test("create, edit and delete reach their routes; a refusal says so, a missing event counts as deleted")
    func writes() async throws {
        let server = Self.serve([
            "POST /api/life-events": (201, #"""
            {"data":{"id":"new","category":"HOME","startDate":"2023-09-14","endDate":null,"precision":"DAY","title":"Umzug","note":null},"error":null}
            """#),
            "PATCH /api/life-events/le1": (422, #"{"data":null,"error":"invalid","meta":{"errorCode":"life_event.invalid"}}"#)
        ])
        let events = Self.events()
        var draft = LifeEventDraft(day: "2023-09-14")
        draft.title = "Umzug"
        draft.category = .home
        #expect(try await events.create(#require(draft.createBody()), attempt: CreateAttempt(), landed: { _ in }) == .done)
        #expect(server.requests.last?.method == "POST")
        #expect(server.requests.last?.body["title"] as? String == "Umzug")
        #expect(await events.update(id: "le1", LifeEventWrite()) == .done)
        #expect(server.requests.count == 1, "an unchanged edit sends nothing")
        var patch = LifeEventWrite()
        patch.title = "Anders"
        #expect(await events.update(id: "le1", patch) == .failed(String(localized: "lifeEvents.saveFailed")))
        #expect(await events.delete(id: "le1") == .done)
        #expect(server.requests.last?.method == "DELETE")
    }

    @Test("the demo stops every write before it goes out")
    func demo() async {
        let server = Self.serve([:])
        let events = Self.events(writesAllowed: false)
        var patch = LifeEventWrite()
        patch.title = "Anders"
        #expect(await events.create(patch, attempt: CreateAttempt(), landed: { _ in }) == .held)
        #expect(await events.update(id: "le1", patch) == .held)
        #expect(await events.delete(id: "le1") == .held)
        #expect(server.requests.isEmpty)
    }

    // MARK: - Empty lanes

    @Test("only empty lanes with a gap the app knows are named, in the server's order")
    func gaps() async {
        let server = Self.serve(["GET /api/timeline/readiness": (200, #"""
        {"data":{"verdict":"thin","since":null,"lanes":[
          {"key":"values","status":"carries","count":80,"detail":null,"gaps":[]},
          {"key":"life","status":"empty","count":0,"detail":null,"gaps":[{"key":"lifeEventsEmpty","count":0,"href":"/timeline?add=lifeEvent"}]},
          {"key":"allergies","status":"empty","count":0,"detail":{"key":"empty","params":{}},"gaps":[]},
          {"key":"medications","status":"thin","count":2,"detail":null,"gaps":[{"key":"medicationsWithoutStart","count":1,"href":"/medications/x?edit=1"}]},
          {"key":"visits","status":"thin","count":1,"detail":null,"gaps":[{"key":"visitsEmpty","count":0,"href":"/visits"}]},
          {"key":"labs","status":"empty","count":0,"detail":null,"gaps":[{"key":"labsEmpty","count":0,"href":"/labs"}]},
          {"key":"future","status":"empty","count":0,"detail":null,"gaps":[{"key":"futureEmpty","count":0,"href":"/future"}]}
        ]},"error":null}
        """#)])
        let events = Self.events()
        await events.loadGaps()
        #expect(events.gaps == [.lifeEventsEmpty, .labsEmpty])
        await events.loadGaps()
        #expect(server.requests.count == 1, "one read per visit")
        await events.loadGaps(again: true)
        #expect(server.requests.count == 2)
    }

    @Test("a refused read shows no hints")
    func gapsRefused() async {
        _ = Self.serve(["GET /api/timeline/readiness": (403, #"{"data":null,"error":"no"}"#)])
        let events = Self.events()
        await events.loadGaps()
        #expect(events.gaps.isEmpty)
    }

    @Test("a hint leads to where its lane is filled")
    func gapTargets() {
        #expect(TimelineGap.lifeEventsEmpty.target == .addLifeEvent)
        #expect(TimelineGap.valuesEmpty.target == .integrations)
        #expect(TimelineGap.vaccinationsEmpty.target == .section(.vaccinations))
        let router = AppRouter()
        router.openTimelineGap(.section(.labs))
        #expect(router.selectedTab == .more)
        #expect(router.morePath.count == 1)
        for gap in TimelineGap.allCases {
            #expect(!gap.sentence.isEmpty && gap.sentence != gap.step)
        }
    }

    @Test("a shared record never sends a life-event request")
    func sharedRecord() {
        #expect(APIClient.recordRoute(for: "/api/life-events") == .unclassified)
        #expect(APIClient.recordRoute(for: "/api/life-events/le1", method: .patch) == .unclassified)
    }
}
