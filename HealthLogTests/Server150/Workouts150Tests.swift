import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// The workouts page contract of server 1.50 (#203, HealthLog#1671): the
/// first page's `sports` and `sources`, `change` on the activity calendar's
/// summary, and the `workouts` list with `summary` and `summaryMeasure` on
/// `module-list-layout`. With the keys the page follows the web; without them
/// it stays as it was.
@Suite("Server 1.50 workouts page", .serialized, .mockURLSession)
@MainActor
struct Workouts150Tests {
    static let allKeys = [
        ServerFeatureKey.workoutsListVocabulary,
        .activityCalendarChange,
        .workoutsSummaryLayout
    ].map(\.rawValue).joined(separator: "\n")

    // MARK: - Decoding

    @Test("the first page carries sports and sources, most frequent first")
    func decodesVocabulary() throws {
        let page = try decode(WorkoutListResponseDTO.self, Fake.listJSON(rows: 1, vocabulary: true))
        #expect(page.sports == [
            WorkoutSportCount(sportType: "running", count: 3),
            WorkoutSportCount(sportType: "cycling", count: 1)
        ])
        #expect(page.sources == ["APPLE_HEALTH", "GARMIN"])
        #expect(page.workouts.count == 1)
    }

    @Test("a later page and an older server carry no vocabulary and still decode")
    func decodesWithoutVocabulary() throws {
        let page = try decode(WorkoutListResponseDTO.self, Fake.listJSON(rows: 2, vocabulary: false, offset: 50))
        #expect(page.sports == nil)
        #expect(page.sources == nil)
        #expect(page.workouts.count == 2)
        #expect(page.meta.offset == 50)
    }

    @Test("a malformed sport entry costs that entry, never the list")
    func vocabularyIsTolerant() throws {
        let json = #"{"workouts":[],"meta":{"total":0,"limit":50,"offset":0,"droppedDuplicates":0},"#
            + #""sports":[{"sportType":"running","count":2},{"count":"x"}],"sources":"GARMIN"}"#
        let page = try decode(WorkoutListResponseDTO.self, json)
        #expect(page.sports == [WorkoutSportCount(sportType: "running", count: 2)])
        #expect(page.sources == nil)
    }

    @Test("change decodes as served: null, positive, negative, absent")
    func decodesChange() throws {
        let month = try decode(ActivityCalendarSummary.self, Fake.calendarJSON(steps: "0.18", minutes: "-0.07", load: "null"))
        #expect(month.summary.steps?.change == 0.18)
        #expect(month.summary.activeMinutes?.change == -0.07)
        #expect(month.summary.load?.change == nil)
        #expect(month.summary.steps?.value == 184_320)
        let old = try decode(ActivityCalendarSummary.self, Fake.calendarJSON(steps: nil, minutes: nil, load: nil))
        #expect(old.summary.steps?.change == nil)
        #expect(old.summary.steps?.value == 184_320)
    }

    @Test("the workouts layout decodes tolerantly with the server defaults")
    func decodesLayout() throws {
        let full = try decode(WorkoutsListLayoutResponse.self, Fake.layoutJSON(summary: "false", measure: "\"load\""))
        #expect(full.workouts == WorkoutsSummaryLayout(summary: false, measure: .load))
        let bare = try decode(WorkoutsListLayoutResponse.self, #"{"version":1,"lists":{"workouts":{"saved":false}}}"#)
        #expect(bare.workouts == .default)
        let odd = try decode(WorkoutsListLayoutResponse.self, Fake.layoutJSON(summary: "\"yes\"", measure: "\"distance\""))
        #expect(odd.workouts == .default)
        let old = try decode(WorkoutsListLayoutResponse.self, #"{"version":1,"lists":{"labs":{"view":"list"}}}"#)
        #expect(old.workouts == nil)
    }

    // MARK: - Change wording

    @Test("change reads as served, null shows nothing")
    func changeWording() {
        let locale = Locale(identifier: "en_US")
        #expect(WorkoutsSummaryText.change(nil, locale: locale) == nil)
        let above = WorkoutsSummaryText.change(0.18, locale: locale)
        #expect(above == String(localized: "workouts.summary.change.above \(HLNumberFormat.percent(18, locale: locale))"))
        let below = WorkoutsSummaryText.change(-0.07, locale: locale)
        #expect(below == String(localized: "workouts.summary.change.below \(HLNumberFormat.percent(7, locale: locale))"))
        #expect(WorkoutsSummaryText.change(0.001, locale: locale) == String(localized: "workouts.summary.change.same"))
        #expect(above != below)
    }

    // MARK: - Filter

    @Test("the sport filter comes from sports, not from the loaded rows")
    func filterFromVocabulary() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: Self.allKeys)
        await store.load()
        #expect(store.workouts.count == 1)
        #expect(store.sportFilterOptions.map(\.sportType) == ["running", "cycling"])
        #expect(store.listSources == ["APPLE_HEALTH", "GARMIN"])

        // A filtered page and a later page keep the vocabulary.
        await store.setSportType("cycling")
        #expect(store.sportFilterOptions.map(\.sportType) == ["running", "cycling"])
        #expect(server.listQueries().last?.contains("sportType=cycling") == true)
    }

    @Test("without the key there is no filter, as before")
    func noFilterWithoutKey() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: nil)
        await store.load()
        #expect(store.sportFilterOptions.isEmpty)
        #expect(store.listSources.isEmpty)
    }

    @Test("one sport offers no filter")
    func singleSportNoFilter() async throws {
        let server = Fake(sports: #"[{"sportType":"running","count":4}]"#)
        let store = try makeStore(server, keys: Self.allKeys)
        await store.load()
        #expect(store.sportFilterOptions.isEmpty)
    }

    // MARK: - Summary and layout

    @Test("with both keys the summary reads the layout and the month")
    func summaryWithKeys() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: Self.allKeys)
        await store.loadSummary()
        let shown = try #require(store.shownSummary)
        #expect(shown.measure == .steps)
        #expect(shown.figure?.change == 0.18)
    }

    @Test("without the keys nothing is asked and no summary shows")
    func summaryWithoutKeys() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: ServerFeatureKey.workoutsListVocabulary.rawValue)
        await store.loadSummary()
        #expect(store.shownSummary == nil)
        #expect(server.paths().isEmpty)
    }

    @Test("the layout switch hides the summary and saves it")
    func switchHidesSummary() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: Self.allKeys)
        await store.loadSummary()
        #expect(store.shownSummary != nil)

        await store.setSummaryShown(false)

        #expect(store.shownSummary == nil)
        let body = try #require(server.putBodies().last)
        #expect(body == ["version": 1, "list": "workouts", "summary": false] as NSDictionary)
    }

    @Test("the measure choice changes the summary and sends only that field")
    func measureChoice() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: Self.allKeys)
        await store.loadSummary()

        await store.setSummaryMeasure(.activeMinutes)

        #expect(store.shownSummary?.measure == .activeMinutes)
        #expect(store.shownSummary?.figure?.change == -0.07)
        let body = try #require(server.putBodies().last)
        #expect(body == ["version": 1, "list": "workouts", "summaryMeasure": "activeMinutes"] as NSDictionary)
    }

    @Test("without the layout key no PUT goes out")
    func noPutWithoutKey() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: ServerFeatureKey.activityCalendarChange.rawValue)
        await store.setSummaryShown(false)
        await store.setSummaryMeasure(.load)
        #expect(server.putBodies().isEmpty)
    }

    @Test("a refused PUT puts the old choice back")
    func failedPutReverts() async throws {
        let server = Fake()
        server.refusePut = true
        let store = try makeStore(server, keys: Self.allKeys)
        await store.loadSummary()
        await store.setSummaryShown(false)
        #expect(store.summaryLayout?.summary == true)
        #expect(store.shownSummary != nil)
    }

    @Test("the PUT body carries no summary field it was not given")
    func putBodyEncoding() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let measure = try String(bytes: encoder.encode(WorkoutsListLayoutPut(summaryMeasure: .load)), encoding: .utf8)
        #expect(measure == #"{"list":"workouts","summaryMeasure":"load","version":1}"#)
        let shown = try String(bytes: encoder.encode(WorkoutsListLayoutPut(summary: true)), encoding: .utf8)
        #expect(shown == #"{"list":"workouts","summary":true,"version":1}"#)
    }

    @Test("a measure the month has no data for falls back to the first it has")
    func measureFallback() {
        let available = ActivityCalendarSummary.Available(steps: false, activeMinutes: true, load: false)
        #expect(WorkoutsSummaryLayout(summary: true, measure: .load).shownMeasure(available: available) == .activeMinutes)
        let none = ActivityCalendarSummary.Available(steps: false, activeMinutes: false, load: false)
        #expect(WorkoutsSummaryLayout.default.shownMeasure(available: none) == nil)
    }

    @Test("logout drops the vocabulary, the layout and the month")
    func logoutClears() async throws {
        let server = Fake()
        let store = try makeStore(server, keys: Self.allKeys)
        await store.load()
        await store.loadSummary()
        #expect(store.sports != nil)
        #expect(store.monthSummary != nil)

        store.clearOnLogout()

        #expect(store.sports == nil)
        #expect(store.sources == nil)
        #expect(store.summaryLayout == nil)
        #expect(store.monthSummary == nil)
        #expect(store.shownSummary == nil)
    }

    @Test("the activity calendar is a measurements read for a shared record")
    func activityRouteSection() {
        #expect(APIClient.recordRoute(for: "/api/activity/calendar") == .section(.measurements))
    }

    // MARK: - Helpers

    private func decode<T: Decodable>(_: T.Type, _ json: String) throws -> T {
        try JSONDecoder.hlDefault.decode(T.self, from: Data(json.utf8))
    }

    private func makeStore(_ server: Fake, keys: String?) throws -> WorkoutsStore {
        MockURLProtocol.install { request in try server.respond(to: request) }
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        let api = APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
        let repo = try WorkoutsRepository(api: api, outbox: OutboxQueue(inMemory: true))
        return WorkoutsStore(repo: repo, featureKeys: { keys })
    }
}

// MARK: - Fake server

/// `GET /api/workouts`, `GET /api/activity/calendar` and `GET`/`PUT
/// /api/settings/module-list-layout` of a 1.50 server.
private final class Fake: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var queries: [String] = []
    private var bodies: [NSDictionary] = []
    private var summary = true
    private var measure = "steps"
    private let sports: String
    var refusePut = false

    init(sports: String = #"[{"sportType":"running","count":3},{"sportType":"cycling","count":1}]"#) {
        self.sports = sports
    }

    func paths() -> [String] {
        lock.withLock { log.filter { $0 != "/api/workouts" } }
    }

    func listQueries() -> [String] {
        lock.withLock { queries }
    }

    func putBodies() -> [NSDictionary] {
        lock.withLock { bodies }
    }

    func respond(to request: URLRequest) throws -> (HTTPURLResponse, Data?) {
        guard let url = request.url else { throw URLError(.badURL) }
        let method = request.httpMethod ?? "GET"
        lock.withLock {
            log.append(url.path)
            if url.path == "/api/workouts" { queries.append(url.query ?? "") }
        }
        switch (method, url.path) {
        case ("GET", "/api/workouts"):
            let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "offset" }?.value ?? "0"
            return ok(url, Self.listJSON(rows: 1, vocabulary: offset == "0", sports: sports))
        case ("GET", "/api/activity/calendar"):
            return ok(url, Self.calendarJSON(steps: "0.18", minutes: "-0.07", load: "null"))
        case ("GET", "/api/settings/module-list-layout"):
            return ok(url, lock.withLock { Self.layoutJSON(summary: "\(summary)", measure: "\"\(measure)\"") })
        case ("PUT", "/api/settings/module-list-layout"):
            if lock.withLock({ refusePut }) {
                let body = #"{"data":null,"error":"refused","meta":{"errorCode":"validation.failed"}}"#
                return (HTTPURLResponse(url: url, statusCode: 422, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            let data = request.httpBody ?? request.bodyStreamDrained() ?? Data()
            let object = (try? JSONSerialization.jsonObject(with: data) as? NSDictionary) ?? [:]
            return lock.withLock {
                bodies.append(object)
                if let shown = object["summary"] as? Bool { summary = shown }
                if let next = object["summaryMeasure"] as? String { measure = next }
                return ok(url, Self.layoutJSON(summary: "\(summary)", measure: "\"\(measure)\""))
            }
        default:
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
    }

    private func ok(_ url: URL, _ data: String) -> (HTTPURLResponse, Data?) {
        (
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
            Data(#"{"data":\#(data),"error":null}"#.utf8)
        )
    }

    static func listJSON(
        rows: Int,
        vocabulary: Bool,
        offset: Int = 0,
        sports: String = #"[{"sportType":"running","count":3},{"sportType":"cycling","count":1}]"#
    ) -> String {
        let items = (0 ..< rows).map { index in
            #"{"id":"w\#(offset + index)","sportType":"running","startedAt":"2026-11-2\#(index)T07:00:00.000Z","#
                + #""durationSec":1800,"source":"APPLE_HEALTH"}"#
        }
        let tail = vocabulary ? #","sports":\#(sports),"sources":["APPLE_HEALTH","GARMIN"]"# : ""
        return #"{"workouts":[\#(items.joined(separator: ","))],"#
            + #""meta":{"total":\#(rows),"limit":50,"offset":\#(offset),"droppedDuplicates":0}\#(tail)}"#
    }

    /// `nil` changes leave the field out (a server before 1.50).
    static func calendarJSON(steps: String?, minutes: String?, load: String?) -> String {
        func comparison(_ value: String, _ change: String?) -> String {
            let field = change.map { #","change":\#($0)"# } ?? ""
            return #"{"value":\#(value),"daysWithData":28,"completedDays":28,"completedValue":\#(value),"#
                + #""usual":1,"usualToDate":1,"referencePeriods":12\#(field)}"#
        }
        return #"{"period":"month","start":"2026-11-01","end":"2026-11-30","#
            + #""available":{"steps":true,"activeMinutes":true,"workouts":true,"load":true},"summary":{"#
            + #""steps":\#(comparison("184320", steps)),"activeMinutes":\#(comparison("1240", minutes)),"#
            + #""workouts":\#(comparison("14", nil)),"load":\#(comparison("58.4", load))}}"#
    }

    static func layoutJSON(summary: String, measure: String) -> String {
        #"{"version":1,"lists":{"labs":{"view":"list","saved":false},"workouts":{"view":"list","order":[],"#
            + #""sortDir":"desc","groupBy":"none","groupsOpen":"expanded","categoryOrder":[],"#
            + #""summary":\#(summary),"summaryMeasure":\#(measure),"saved":true}}}"#
    }
}

private extension URLRequest {
    /// `URLProtocol` hands a PUT body over as a stream; read it back.
    func bodyStreamDrained() -> Data? {
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
