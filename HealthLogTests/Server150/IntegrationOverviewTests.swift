import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

// Server 1.50, feature `integrations.overview` (#203): `GET
// /api/integrations/overview` sends one row per data source and delivery
// channel, sources first, with the one status word. The integrations list
// shows those rows as served; a server without the key keeps the list the app
// built from the provider status routes.

@Suite("Server 1.50: integrations overview", .serialized, .mockURLSession)
struct IntegrationOverviewTests {
    private typealias Presentation = IntegrationOverviewPresentation

    /// The contract's example plus what a newer server could add: a key, a
    /// status word and a reason this build does not know, and a broken row.
    static let body = #"""
    {"data":{"items":[
      {"key":"withings","group":"source","setUp":true,"status":"error","reason":"reauth_required",
       "lastAt":"2026-11-24T05:12:00.000Z","offered":true,"setupNote":null},
      {"key":"apple-health","group":"source","setUp":true,"status":"active","reason":"data_arriving",
       "lastAt":"2026-11-27T06:00:00.000Z","offered":true,"setupNote":null},
      {"key":"oura","group":"source","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":true,"setupNote":"own_credentials"},
      {"key":"garmin","group":"source","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":false,"setupNote":null},
      {"key":"sleep-ring-9","group":"source","setUp":true,"status":"napping","reason":"moon_phase",
       "lastAt":null,"offered":true,"setupNote":null},
      {"group":"source","setUp":true},
      {"key":"telegram","group":"channel","setUp":true,"status":"active","reason":null,
       "lastAt":"2026-11-26T20:30:00.000Z","offered":true,"setupNote":null},
      {"key":"ntfy","group":"channel","setUp":true,"status":"off","reason":"switched_off",
       "lastAt":null,"offered":true,"setupNote":null},
      {"key":"webhook","group":"channel","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":true,"setupNote":null},
      {"key":"email","group":"channel","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":true,"setupNote":null},
      {"key":"apns","group":"channel","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":true,"setupNote":null},
      {"key":"carrier-pigeon","group":"post","setUp":false,"status":null,"reason":null,
       "lastAt":null,"offered":true,"setupNote":null}
    ]},"error":null}
    """#

    private struct Envelope: Decodable {
        let data: IntegrationOverview
    }

    private static func overview() throws -> IntegrationOverview {
        try JSONDecoder.hlDefault.decode(Envelope.self, from: Data(body.utf8)).data
    }

    private func makeAPI() -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.0",
            buildNumber: "1"
        )
        return APIClient(environment: env, keychain: InMemoryKeychain(), sessionConfiguration: .mock())
    }

    private static func response(_ request: URLRequest, status: Int = 200, body: String) -> (HTTPURLResponse, Data?) {
        (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }

    // MARK: - Wire

    @Test("the rows decode as sent, in the server's order; a row without a key is left out")
    func decodes() throws {
        let overview = try Self.overview()
        #expect(overview.items.map(\.key) == [
            "withings", "apple-health", "oura", "garmin", "sleep-ring-9", "telegram", "ntfy", "webhook", "email", "apns",
            "carrier-pigeon"
        ])
        let withings = try #require(overview.item("withings"))
        #expect(withings.knownStatus == .error)
        #expect(withings.reason == "reauth_required")
        #expect(withings.lastAt != nil)
        #expect(withings.setUp && withings.offered)
        let oura = try #require(overview.item("oura"))
        #expect(oura.status == nil && oura.knownStatus == nil)
        #expect(oura.setupNote == "own_credentials")
    }

    @Test("a row without `offered` never reaches the add list; other missing fields read as not set up")
    func tolerant() throws {
        let item = try JSONDecoder.hlDefault.decode(IntegrationOverviewItem.self, from: Data(#"{"key":"polar"}"#.utf8))
        #expect(!item.setUp && !item.offered && item.knownGroup == nil && item.knownStatus == nil)
        #expect(IntegrationOverview(items: [item]).addable.isEmpty)
    }

    // MARK: - The lists

    @Test("set-up rows by group in the server's order, sources before channels")
    func setUpRows() throws {
        let overview = try Self.overview()
        #expect(overview.setUp(.source).map(\.key) == ["withings", "apple-health", "sleep-ring-9"])
        #expect(overview.setUp(.channel).map(\.key) == ["telegram", "ntfy"])
    }

    @Test("Add shows not set up and offered, nothing else; never apns, never an unknown group")
    func addable() throws {
        let overview = try Self.overview()
        #expect(overview.addable.map(\.key) == ["oura", "webhook", "email"])
        let stray = IntegrationOverview(items: [IntegrationOverviewItem(key: "apns", group: "channel", setUp: false, offered: true)])
        #expect(stray.addable.isEmpty)
    }

    // MARK: - Status word and the line under the name

    @Test("the status word is the server's: one text state per word, none for an unknown word or a row not set up")
    func statusWord() throws {
        let overview = try Self.overview()
        let words = Set(IntegrationOverviewItem.Status.allCases.map(Presentation.statusWord))
        #expect(words.count == 3 && !words.contains(""))
        #expect(try Presentation.pill(#require(overview.item("apple-health"))) == .connected(label: Presentation.statusWord(.active)))
        #expect(try Presentation.pill(#require(overview.item("withings"))) == .error(label: Presentation.statusWord(.error)))
        #expect(try Presentation.pill(#require(overview.item("ntfy"))) == .disconnected(label: Presentation.statusWord(.off)))
        #expect(try Presentation.pill(#require(overview.item("sleep-ring-9"))) == nil)
        #expect(try Presentation.pill(#require(overview.item("oura"))) == nil)
    }

    @Test("not active: the reason under the name; active: when it last worked; neither: not yet")
    func metaRule() throws {
        let overview = try Self.overview()
        #expect(try Presentation.meta(#require(overview.item("withings"))) == .reason("reauth_required"))
        #expect(try Presentation.meta(#require(overview.item("ntfy"))) == .reason("switched_off"))
        let health = try #require(overview.item("apple-health"))
        #expect(try Presentation.meta(health) == .lastAt(#require(health.lastAt)))
        // An active row without `lastAt` falls back to its reason.
        let fresh = IntegrationOverviewItem(key: "polar", group: "source", setUp: true, status: "active", reason: "first_sync_pending")
        #expect(Presentation.meta(fresh) == .reason("first_sync_pending"))
        // An unknown reason is never shown as a code.
        #expect(try Presentation.meta(#require(overview.item("sleep-ring-9"))) == .never)
        #expect(Presentation.reasonLine("moon_phase") == nil)
    }

    @Test("every reason code and every known key has its words; the lines never show a raw key")
    func words() {
        for code in Presentation.reasonCodes {
            let line = Presentation.reasonLine(code)
            #expect(line != nil && line != "integration.overview.reason.\(code)", "\(code)")
        }
        for key in ["health-connect-remote", "document-sources", "web-push", "webhook", "email", "apns"] {
            #expect(!Presentation.name(key).hasPrefix("integration.overview"), "\(key)")
        }
        let line = Presentation.metaLine(IntegrationOverviewItem(key: "x", group: "source", setUp: true, status: "active"))
        #expect(!line.isEmpty && !line.hasPrefix("integration.overview"))
    }

    @Test("last worked: today, yesterday, else the date, each with the time")
    func whenWords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 12)))
        let today = Presentation.when(now.addingTimeInterval(-3600), now: now, calendar: calendar)
        let yesterday = Presentation.when(now.addingTimeInterval(-86400), now: now, calendar: calendar)
        let earlier = Presentation.when(now.addingTimeInterval(-5 * 86400), now: now, calendar: calendar)
        #expect(Set([today, yesterday, earlier]).count == 3)
        #expect(![today, yesterday, earlier].contains { $0.hasPrefix("integration.overview") })
    }

    // MARK: - Unknown keys and where rows lead

    @Test("a key this build does not know gets a neutral row: its own name, a plain symbol, no way in")
    func unknownKey() throws {
        let item = try #require(Self.overview().item("sleep-ring-9"))
        #expect(Presentation.name(item.key) == "sleep-ring-9")
        #expect(Presentation.icon(item.key) == "link")
        #expect(Presentation.route(item) == nil && Presentation.addRoute(item) == nil)
        #expect(!Presentation.addLine(item).isEmpty)
    }

    @Test("rows lead to the pages the app has; apns has no add path, web-only sources none either; email is set up on Notifications")
    func routes() {
        func item(_ key: String, _ group: String = "source") -> IntegrationOverviewItem {
            IntegrationOverviewItem(key: key, group: group, setUp: false)
        }
        #expect(Presentation.route(item("apple-health")) == .appleHealthDetail)
        #expect(Presentation.route(item("oura")) == .integration(.oura))
        #expect(Presentation.route(item("nightscout")) == .integration(.nightscout))
        #expect(Presentation.route(item("telegram", "channel")) == .notifications)
        #expect(Presentation.route(item("apns", "channel")) == .notifications)
        #expect(Presentation.route(item("document-sources")) == nil)
        #expect(Presentation.addRoute(item("withings")) == .integration(.withings))
        #expect(Presentation.addRoute(item("ntfy", "channel")) == .notifications)
        #expect(Presentation.addRoute(item("apns", "channel")) == nil)
        #expect(Presentation.addRoute(item("email", "channel")) == .notifications)
        // #286: the three that used to say "Connect on the web".
        #expect(Presentation.addRoute(item("dawarich")) == .integration(.dawarich))
        #expect(Presentation.addRoute(item("garmin")) == .integration(.garmin))
        #expect(Presentation.addRoute(item("google-health")) == .integration(.googleHealth))
        #expect(Presentation.addRoute(item("document-sources")) == nil)
        // What needs the person's own credentials says so; a web-only row says that instead.
        let own = IntegrationOverviewItem(key: "oura", group: "source", setUp: false, setupNote: "own_credentials")
        #expect(Presentation.addLine(own) != Presentation.addLine(item("oura")))
        #expect(Presentation.addLine(item("dawarich")) != Presentation.addLine(item("garmin")))
        #expect(Presentation.addLine(item("document-sources")) == Presentation.addLine(item("health-connect-remote")))
    }

    /// The overview keys of the server (`OVERVIEW_SOURCE_KEYS` and
    /// `OVERVIEW_CHANNEL_KEYS`, `src/lib/integrations/overview.ts`, tag
    /// v1.50.2). A key the server adds goes here, and the test below then
    /// fails until the app knows it, instead of the list showing it raw.
    static let serverKeys = [
        "apple-health", "health-connect-app", "withings", "whoop", "google-health", "garmin", "oura", "polar",
        "strava", "nightscout", "dawarich", "health-connect-remote", "document-sources",
        "telegram", "ntfy", "web-push", "webhook", "email", "apns"
    ]

    @Test("every key of the server's overview is known: a name of its own, a symbol of its own")
    func everyServerKeyKnown() {
        for key in Self.serverKeys {
            #expect(Presentation.isKnown(key), "\(key)")
            // ntfy writes its name in lower case, the same as its key.
            #expect(Presentation.name(key) != key || key == "ntfy", "\(key)")
            #expect(!Presentation.name(key).hasPrefix("integration.overview"), "\(key)")
            #expect(Presentation.icon(key) != "link", "\(key)")
        }
    }

    @Test("the Android sync: the web's name, the Health Connect symbol, no way in, a line that names the Android app")
    func healthConnectApp() {
        let add = IntegrationOverviewItem(key: "health-connect-app", group: "source", setUp: false, offered: true)
        #expect(Presentation.name(add.key) == "HealthLog Sync")
        #expect(Presentation.icon(add.key) == "link.circle.fill")
        #expect(Presentation.addRoute(add) == nil)
        let line = Presentation.addLine(add)
        #expect(!line.isEmpty && !line.hasPrefix("integration.overview"))
        #expect(line != Presentation.addLine(IntegrationOverviewItem(key: "document-sources", group: "source", setUp: false)))
        #expect(IntegrationOverview(items: [add]).addable.map(\.key) == ["health-connect-app"])
        // A paired device is a set-up row the app only shows.
        let paired = IntegrationOverviewItem(key: "health-connect-app", group: "source", setUp: true, status: "active")
        #expect(Presentation.route(paired) == nil)
        #expect(IntegrationOverview(items: [paired]).setUp(.source).map(\.key) == ["health-connect-app"])
    }

    // MARK: - With and without the key

    @Test("with the key the model reads the route; without it nothing is asked and the old list stands")
    @MainActor
    func gating() async {
        let api = makeAPI()
        let seen = OverviewProbe()
        MockURLProtocol.install { req in
            seen.append(req.url!.path)
            return Self.response(req, body: Self.body)
        }
        let closed = IntegrationOverviewModel()
        await closed.load(api: api, isOpen: false)
        #expect(closed.overview == nil && closed.hasSettled)
        #expect(seen.all.isEmpty)

        let open = IntegrationOverviewModel()
        #expect(!open.hasSettled)
        await open.load(api: api, isOpen: true)
        #expect(open.overview?.items.count == 11)
        #expect(seen.all == [IntegrationOverviewRepository.path])
    }

    @Test("a failed first read leaves the old list; a later failed read keeps the last answer; a lost key clears it")
    @MainActor
    func failures() async {
        let api = makeAPI()
        let fails = OverviewProbe()
        MockURLProtocol.install { req in
            fails.value
                ? Self.response(req, status: 404, body: #"{"data":null,"error":{"code":"not_found","message":"x"}}"#)
                : Self.response(req, body: Self.body)
        }
        fails.value = true
        let model = IntegrationOverviewModel()
        await model.load(api: api, isOpen: true)
        #expect(model.overview == nil && model.hasSettled)
        fails.value = false
        await model.load(api: api, isOpen: true)
        #expect(model.overview != nil)
        fails.value = true
        await model.load(api: api, isOpen: true)
        #expect(model.overview != nil)
        await model.load(api: api, isOpen: false)
        #expect(model.overview == nil)
    }

    @Test("the key is one of the remembered feature keys")
    func featureKey() throws {
        let suite = "s150.overview.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(!ServerFeatureKeys.isOpen(.integrationsOverview, defaults: defaults))
        ServerFeatureKeys.record(["integrations.overview", "account.dismissed-hints", "something.else"], defaults: defaults)
        #expect(ServerFeatureKeys.isOpen(.integrationsOverview, defaults: defaults))
        #expect(ServerFeatureKeys.isOpen(.accountDismissedHints, defaults: defaults))
    }
}

/// What a `@Sendable` request handler records and reads.
private final class OverviewProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    private var failing = false

    func append(_ path: String) {
        lock.withLock { paths.append(path) }
    }

    var all: [String] {
        lock.withLock { paths }
    }

    var value: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }
}

// swiftlint:enable force_unwrapping
