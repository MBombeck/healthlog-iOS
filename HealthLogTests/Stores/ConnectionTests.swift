import Foundation
@testable import HealthLog
import Testing

// #286: one table, one repository, one store and one page for every
// source the server fetches from. The first suite pins what the app sends,
// provider by provider, against the server's route files (v1.50.2); the
// route gate checks the same requests against the pinned server, from the
// `expansions` of its ledger.

/// Records every request and answers with the JSON put down for its path. A
/// path with several answers gives them one after another and keeps the last.
private final class ConnectionAPIStub: APIClientProtocol, @unchecked Sendable {
    struct Call: Equatable {
        let method: HTTPMethod
        let path: String
        let body: String?
        let maxRetries: Int
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var answers: [String: [Result<String, HLError>]]
    /// Runs before an answer goes back, while the request is on its way.
    var onSend: (@Sendable (String) async -> Void)?
    /// The same for an answer that may be a refusal.
    var beforeAnswer: (@Sendable (String) async -> Void)?

    init(_ answers: [String: [Result<String, HLError>]] = [:]) {
        self.answers = answers
    }

    var calls: [Call] {
        lock.withLock { recorded }
    }

    func sent(_ path: String) -> [Call] {
        calls.filter { $0.path == path }
    }

    private func take(_ request: APIRequest<some Sendable>) throws -> Data {
        try lock.withLock {
            recorded.append(Call(
                method: request.method,
                path: request.path,
                body: request.body.flatMap { String(bytes: $0, encoding: .utf8) },
                maxRetries: request.maxRetries
            ))
            var queue = answers[request.path] ?? [.success("{}")]
            let answer = queue.count > 1 ? queue.removeFirst() : queue[0]
            answers[request.path] = queue
            return try Data(answer.get().utf8)
        }
    }

    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        await beforeAnswer?(request.path)
        let data = try take(request)
        await onSend?(request.path)
        return try JSONDecoder.hlDefault.decode(T.self, from: data)
    }

    func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
        _ = try take(request)
        await onSend?(request.path)
    }

    func download(_: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        throw HLError.canceled
    }
}

private func refusal(_ status: Int, _ code: String?) -> Result<String, HLError> {
    .failure(.server(status: status, code: code, message: "The server's English sentence"))
}

private let connectedBody = #"{"connected":true,"configured":true}"#
private let savedHome7 = #"{"homePlaceId":7,"homeCountry":null}"#
private let emptyBody = #"{"connected":false,"configured":false,"available":false}"#

@Suite("Connections: what goes to the server")
struct ConnectionContractTests {
    @Test("status is read and disconnect is POSTed, for every provider", arguments: ConnectionProvider.allCases)
    func everyProvider(provider: ConnectionProvider) async throws {
        let api = ConnectionAPIStub(["/api/\(provider.rawValue)/status": [.success(connectedBody)]])
        let repo = ConnectionRepository(api: api, provider: provider)
        #expect(try await repo.status().connected)
        try await repo.disconnect()
        #expect(api.calls.map(\.method) == [.get, .post])
        #expect(api.calls.map(\.path) == ["/api/\(provider.rawValue)/status", "/api/\(provider.rawValue)/disconnect"])
    }

    @Test("the keys are the server's (`OVERVIEW_SOURCE_KEYS`), and each leads to its page")
    func keys() {
        let served = Set(IntegrationOverviewTests.serverKeys)
        for provider in ConnectionProvider.allCases where provider != .fitbit {
            #expect(served.contains(provider.rawValue), "\(provider.rawValue)")
            #expect(IntegrationRoute(source: provider.rawValue)?.provider == provider)
        }
        #expect(IntegrationRoute(source: "fitbit") == nil)
        #expect(IntegrationRoute(source: "whoop") == .whoop)
        #expect(IntegrationRoute(source: "telegram") == nil)
    }

    @Test("the live test asks the provider's own route, once", arguments: [
        (ConnectionProvider.withings, "/api/integrations/withings/test"),
        (.googleHealth, "/api/integrations/google-health/test"),
        (.garmin, "/api/garmin/test"),
        (.oura, "/api/oura/test"),
        (.polar, "/api/polar/test"),
        (.strava, "/api/strava/test"),
        (.nightscout, "/api/nightscout/test"),
        (.dawarich, "/api/dawarich/test")
    ])
    func test(provider: ConnectionProvider, path: String) async throws {
        let api = ConnectionAPIStub([path: [.success(#"{"ok":true,"latencyMs":42,"lastSyncedAt":null}"#)]])
        let result = try await ConnectionRepository(api: api, provider: provider).test()
        #expect(result.ok && result.latencyMs == 42)
        // Five a minute per account: a retry would spend them on one tap.
        #expect(api.calls.map(\.maxRetries) == [0])
        #expect(api.calls.map(\.method) == [.post])
    }

    @Test("resume exists for Withings and Google Health only")
    func resume() async throws {
        let withRoute = ConnectionProvider.allCases.filter { $0.resumePath != nil }
        #expect(withRoute == [.withings, .googleHealth])
        let api = ConnectionAPIStub(["/api/integrations/withings/resume": [.success(#"{"resumed":true,"wasParked":true}"#)]])
        try await ConnectionRepository(api: api, provider: .withings).resume()
        #expect(api.calls.map(\.path) == ["/api/integrations/withings/resume"])
    }

    /// What the server's schemas take. Dawarich's is closed: one field more
    /// is a 422.
    @Test("connect sends exactly the fields of the provider's schema, trimmed", arguments: [
        (ConnectionProvider.garmin, ["apiKey", "region", "validityDays"]),
        (.dawarich, ["apiKey", "url"]),
        // Without `allowPrivateHost`: the server ignores it.
        (.nightscout, ["token", "url"])
    ])
    func connect(provider: ConnectionProvider, fields: [String]) async throws {
        let api = ConnectionAPIStub()
        let details = ConnectionDetails(address: " https://place.example ", key: "abcdefghijklmnop\n", validityDays: 90)
        try await ConnectionRepository(api: api, provider: provider).connect(details)
        let call = try #require(api.sent("/api/\(provider.rawValue)/connect").first)
        #expect(call.method == .post && call.maxRetries == 0)
        let body = try #require(call.body)
        let json = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(json.keys.sorted() == fields)
        #expect((json["apiKey"] ?? json["token"]) as? String == "abcdefghijklmnop")
        if let url = json["url"] { #expect(url as? String == "https://place.example") }
    }

    @Test("a provider with a sign-in takes no key", arguments: ConnectionProvider.allCases.filter(\.usesSignIn))
    func signInTakesNoKey(provider: ConnectionProvider) async {
        let api = ConnectionAPIStub()
        await #expect(throws: ConnectionUnsupported.self) {
            try await ConnectionRepository(api: api, provider: provider).connect(ConnectionDetails(key: "x"))
        }
        #expect(api.calls.isEmpty)
    }

    @Test("the person's own app: PUT with both parts, DELETE to forget", arguments: [
        ConnectionProvider.withings, .googleHealth, .oura, .polar, .strava
    ])
    func ownApp(provider: ConnectionProvider) async throws {
        let api = ConnectionAPIStub()
        let repo = ConnectionRepository(api: api, provider: provider)
        try await repo.saveCredentials(clientId: "id-1", clientSecret: "part-2")
        try await repo.deleteCredentials()
        #expect(api.calls.map(\.path) == Array(repeating: "/api/\(provider.rawValue)/credentials", count: 2))
        #expect(api.calls.map(\.method) == [.put, .delete])
        let body = try #require(api.calls.first?.body)
        let decoded = try JSONDecoder().decode(BYOCredentialsBody.self, from: Data(body.utf8))
        #expect(decoded.clientId == "id-1" && decoded.clientSecret == "part-2")
    }

    @Test("Dawarich: places are read, the home place is PATCHed as an id")
    func home() async throws {
        let api = ConnectionAPIStub([
            "/api/dawarich/places": [.success(#"{"places":[{"id":7,"name":"Home"},{"id":9,"name":"Work"}]}"#)],
            "/api/dawarich/settings": [.success(#"{"homePlaceId":7,"homeCountry":null}"#)]
        ])
        let repo = ConnectionRepository(api: api, provider: .dawarich)
        #expect(try await repo.places().map(\.id) == [7, 9])
        #expect(try await repo.saveHome(placeID: 7) == 7)
        let call = try #require(api.sent("/api/dawarich/settings").first)
        #expect(call.method == .patch)
        #expect(call.body == #"{"homePlaceId":7}"#)
    }

    @Test("a sign-in starts on the settings page, which asks to sign in, never on the connect route")
    func signInPage() throws {
        let base = try #require(URL(string: "https://health.example/app"))
        #expect(ConnectionProvider.googleHealth.signInPage(on: base)?.absoluteString
            == "https://health.example/app/settings/integrations#google-health")
        #expect(ConnectionProvider.googleHealth.returnAddress(on: base)?.absoluteString
            == "https://health.example/app/api/google-health/callback")
        #expect(ConnectionProvider.garmin.signInPage(on: base) == nil)
        #expect(ConnectionProvider.garmin.returnAddress(on: base) == nil)
    }

    @Test("an older server's connections are listed only where it names them; a broken entry is skipped")
    func listed() async throws {
        let api = ConnectionAPIStub(["/api/integrations/status": [.success(#"""
        {"threshold":3,"integrations":[
          {"integration":"withings","connected":true},
          {"integration":"somethingNew","connected":"maybe"},
          {"integration":"dawarich","connected":true,
           "health":{"state":"degraded","reason":"no_new_data","since":"2026-11-01T08:00:00.000Z","action":null,"unavailable":[]}}
        ]}
        """#)]])
        let listed = try await IntegrationOverviewRepository(api: api).listedConnections()
        #expect(listed.entry(.dawarich)?.connected == true)
        #expect(listed.entry(.dawarich)?.health?.reason == .noNewData)
        #expect(listed.entry(.garmin) == nil)
    }
}

@MainActor
@Suite("Connections: the store")
struct ConnectionStoreTests {
    private func store(_ provider: ConnectionProvider, _ api: ConnectionAPIStub) -> ConnectionStore {
        ConnectionStore(repo: ConnectionRepository(api: api, provider: provider))
    }

    @Test("connect, then the state is read again")
    func connect() async {
        let api = ConnectionAPIStub(["/api/garmin/status": [.success(emptyBody), .success(connectedBody)]])
        let store = store(.garmin, api)
        await store.loadStatus()
        #expect(store.stage == .details)
        let done = await store.connect(ConnectionDetails(key: "abcdefghijklmnop"))
        #expect(done && store.stage == .connected && store.error == nil && !store.isWorking)
    }

    @Test("a refused key stays on the form and says so in the app's words")
    func refused() async throws {
        let api = ConnectionAPIStub([
            "/api/garmin/status": [.success(emptyBody)],
            "/api/garmin/connect": [refusal(422, "garmin.key_refused")]
        ])
        let store = store(.garmin, api)
        await store.loadStatus()
        #expect(await store.connect(ConnectionDetails(key: "abcdefghijklmnop")) == false)
        #expect(store.stage == .details && !store.isWorking)
        let sentence = try ConnectionErrorText.sentence(for: #require(store.error), provider: .garmin)
        #expect(sentence == String(localized: "connection.error.refused \("Garmin")"))
    }

    @Test("the sign-in opens the page once and reads the state when it is closed")
    func signIn() async {
        let api = ConnectionAPIStub(["/api/oura/status": [.success(connectedBody)]])
        let opened = OpenedPages()
        let store = ConnectionStore(repo: ConnectionRepository(api: api, provider: .oura)) { opened.urls.append($0) }
        await store.signIn(baseURL: URL(string: "https://health.example"))
        #expect(opened.urls.map(\.absoluteString) == ["https://health.example/settings/integrations#oura"])
        #expect(store.isConnected == true && !store.isWorking)
        await store.signIn(baseURL: nil)
        #expect(opened.urls.count == 1)
    }

    @MainActor
    private final class OpenedPages {
        var urls: [URL] = []
    }

    @Test("after disconnecting nothing of the old connection is said any more")
    func disconnect() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody), .success(emptyBody)],
            "/api/dawarich/test": [.success(#"{"ok":true}"#)],
            "/api/dawarich/places": [.success(#"{"places":[{"id":7,"name":"Home"}]}"#)]
        ])
        let store = store(.dawarich, api)
        await store.loadStatus()
        await store.testConnection()
        await store.loadPlaces()
        #expect(store.lastTestResult?.ok == true && store.places?.count == 1)
        await store.disconnect()
        #expect(store.stage == .details)
        #expect(store.lastTestResult == nil && store.places == nil && store.syncState == .idle)
    }

    @Test("a failed test leaves its reason; the state stays")
    func failedTest() async {
        let api = ConnectionAPIStub([
            "/api/withings/status": [.success(connectedBody)],
            "/api/integrations/withings/test": [refusal(502, "timeout")]
        ])
        let store = store(.withings, api)
        await store.loadStatus()
        await store.testConnection()
        #expect(store.error.flatMap(ConnectionErrorText.cause) == .unreachable)
        #expect(store.lastTestResult == nil && store.stage == .connected && !store.isWorking)
    }

    @Test("Dawarich only queues: queued and already on its way are two answers", arguments: [
        (#"{"enqueued":true}"#, ManualSyncState.queued),
        (#"{"enqueued":false}"#, .alreadyRunning)
    ])
    func queued(body: String, expected: ManualSyncState) async {
        let api = ConnectionAPIStub(["/api/dawarich/sync": [.success(body)], "/api/dawarich/status": [.success(connectedBody)]])
        let store = store(.dawarich, api)
        await store.syncNow()
        #expect(store.syncState == expected && store.error == nil)
    }

    @Test("Google Health's running fetch is no failure")
    func alreadyRunning() async {
        let api = ConnectionAPIStub(["/api/google-health/sync": [refusal(409, "sync_in_progress")]])
        let store = store(.googleHealth, api)
        await store.syncNow()
        #expect(store.syncState == .alreadyRunning && store.error == nil)
    }

    @Test("a chosen home place that was not saved goes back to the one before")
    func home() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody)],
            "/api/dawarich/settings": [.success(savedHome7), refusal(502, "dawarich.unreachable")]
        ])
        let store = store(.dawarich, api)
        await store.loadStatus()
        await store.saveHome(placeID: 7)
        #expect(store.chosenHomeID == 7)
        await store.saveHome(placeID: 9)
        #expect(store.chosenHomeID == 7)
        #expect(store.error.flatMap(ConnectionErrorText.cause) == .unreachable)
    }

    /// A place id means nothing on another instance; the server drops the
    /// stored home for it (`sealDawarichPrefs(EMPTY_DAWARICH_PREFS)`).
    @Test("other details: the old instance's places and home are gone, the new places are read at once")
    func otherInstance() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody)],
            "/api/dawarich/settings": [.success(savedHome7)],
            "/api/dawarich/places": [
                .success(#"{"places":[{"id":7,"name":"Home"}]}"#),
                .success(#"{"places":[{"id":7,"name":"Elsewhere"}]}"#)
            ]
        ])
        let store = store(.dawarich, api)
        await store.loadStatus()
        await store.loadPlaces()
        await store.saveHome(placeID: 7)
        #expect(store.chosenHomeID == 7)
        #expect(await store.connect(ConnectionDetails(address: "https://b.example", key: "k")))
        #expect(store.chosenHomeID == nil)
        #expect(store.places?.map(\.name) == ["Elsewhere"])
        await store.saveHome(placeID: 7)
        #expect(api.sent("/api/dawarich/settings").count == 2)
    }

    @Test("a home place taken away elsewhere is not shown any more")
    func homeTakenAway() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody), .success(#"{"connected":true,"homePlaceSet":false}"#)],
            "/api/dawarich/settings": [.success(savedHome7)]
        ])
        let store = store(.dawarich, api)
        await store.saveHome(placeID: 7)
        #expect(store.chosenHomeID == 7)
        await store.loadStatus()
        #expect(store.chosenHomeID == nil)
    }

    @Test("a saved home stays when only the read after it fails")
    func homeSavedReadFailed() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody), refusal(500, nil)],
            "/api/dawarich/settings": [.success(savedHome7)]
        ])
        let store = store(.dawarich, api)
        await store.loadStatus()
        await store.saveHome(placeID: 7)
        #expect(store.chosenHomeID == 7 && store.error != nil && !store.isWorking)
    }

    @Test("details the server took are taken, also when only the read after it fails")
    func connectedReadFailed() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody), .success(connectedBody), refusal(500, nil)],
            "/api/dawarich/settings": [.success(savedHome7)]
        ])
        let store = store(.dawarich, api)
        await store.loadStatus()
        await store.saveHome(placeID: 7)
        store.draft.address = "https://b.example"
        #expect(await store.connect(ConnectionDetails(store.draft, key: "k")))
        #expect(store.chosenHomeID == nil && store.draft.isEmpty && store.error != nil)
    }

    @Test("signing out while the home is saved leaves no place behind, saved or refused", arguments: [true, false])
    func homeSignedOut(isSaved: Bool) async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody)],
            "/api/dawarich/settings": [.success(savedHome7), isSaved ? .success(savedHome7) : refusal(502, "dawarich.unreachable")]
        ])
        let stores = ConnectionStores(api: api)
        let store = stores[.dawarich]
        await store.saveHome(placeID: 7)
        #expect(store.chosenHomeID == 7)
        api.beforeAnswer = { path in
            if path == "/api/dawarich/settings" { await stores.clearOnLogout() }
        }
        await store.saveHome(placeID: 9)
        #expect(store.chosenHomeID == nil && store.status == nil && store.error == nil && !store.isWorking)
    }

    @Test("a refused key while fetching: one sentence, not the server's, and the form it needs is asked for")
    func syncRefused() async throws {
        let refused = #"{"connected":true,"health":{"state":"action_required","reason":"reauth_required","action":"reconnect","unavailable":[]}}"#
        let api = ConnectionAPIStub([
            "/api/garmin/status": [.success(connectedBody), .success(refused)],
            "/api/garmin/sync": [refusal(422, "garmin.key_refused")]
        ])
        let store = store(.garmin, api)
        await store.loadStatus()
        #expect(!store.needsNewDetails)
        await store.syncNow()
        #expect(!store.syncState.hasMessage)
        let sentence = try ConnectionErrorText.sentence(for: #require(store.error), provider: .garmin)
        #expect(sentence == String(localized: "connection.error.refused \("Garmin")"))
        #expect(store.needsNewDetails && !store.isWorking)
    }

    @Test("too soon: nothing ran, so nothing is read again")
    func syncTooSoon() async {
        let api = ConnectionAPIStub(["/api/garmin/sync": [refusal(429, "rate_limited_self")]])
        let store = store(.garmin, api)
        await store.syncNow()
        #expect(store.syncState == .rateLimited(retryAfter: nil) && store.error == nil)
        #expect(api.sent("/api/garmin/status").isEmpty)
    }

    /// The server says `resume` for every parked source and has the route for
    /// some. Either the page has a button, or the form is open.
    @Test("every paused source has a step it can take", arguments: ConnectionProvider.allCases.filter { $0 != .fitbit })
    func pausedHasAStep(provider: ConnectionProvider) async {
        let paused = #"{"connected":true,"health":{"state":"action_required","reason":"paused_after_errors","action":"resume","unavailable":[]}}"#
        let store = store(provider, ConnectionAPIStub(["/api/\(provider.rawValue)/status": [.success(paused)]]))
        await store.loadStatus()
        #expect(store.nextStep == (provider.resumePath == nil ? .reconnect : .resume))
        #expect(store.needsNewDetails == !provider.usesSignIn)
        #expect(store.needsSignIn == (provider.usesSignIn && provider.resumePath == nil))
    }

    @Test("a closed sign-in that connected nothing here is said, and a new attempt starts clean")
    func signInLeftNothing() async {
        let api = ConnectionAPIStub(["/api/oura/status": [
            .success(#"{"connected":false,"available":true}"#), .success(connectedBody)
        ]])
        let store = store(.oura, api)
        await store.signIn(baseURL: URL(string: "https://health.example"))
        #expect(store.signInLeftNothing)
        await store.signIn(baseURL: URL(string: "https://health.example"))
        #expect(store.isConnected == true && !store.signInLeftNothing)
    }

    @Test("a permission left out on purpose is no sign-in that went missing")
    func signInLimited() async {
        let limited = #"{"connected":true,"health":{"state":"limited","reason":"permission_limited","action":"reconnect","unavailable":[]}}"#
        let store = store(.oura, ConnectionAPIStub(["/api/oura/status": [.success(limited)]]))
        await store.signIn(baseURL: URL(string: "https://health.example"))
        #expect(store.needsSignIn && !store.signInLeftNothing)
    }

    @Test("what is no secret waits for the key: kept after a refusal, gone once taken or signed out")
    func draft() async {
        let api = ConnectionAPIStub([
            "/api/dawarich/status": [.success(connectedBody)],
            "/api/dawarich/connect": [refusal(422, "dawarich.credentials_rejected"), .success("{}")]
        ])
        let store = store(.dawarich, api)
        store.draft.address = "https://a.example"
        #expect(await store.connect(ConnectionDetails(store.draft, key: "k")) == false)
        #expect(store.draft.address == "https://a.example")
        #expect(await store.connect(ConnectionDetails(store.draft, key: "k")))
        #expect(store.draft.isEmpty)
        #expect(api.sent("/api/dawarich/connect").allSatisfy { $0.body?.contains("a.example") == true })
        store.draft.clientID = "id-1"
        #expect(!store.draft.isEmpty)
        store.clearOnLogout()
        #expect(store.draft.isEmpty)
    }

    @Test("new details are asked for: a reconnect, or a key that ends")
    func needsNewDetails() async {
        let expiring = #"{"connected":true,"keyExpiry":{"state":"expired","expiresAt":"2026-12-01T12:00:00.000Z"}}"#
        let reconnect = #"{"connected":true,"health":{"state":"action_required","reason":"reauth_required","action":"reconnect","unavailable":[]}}"#
        let paused = #"{"connected":true,"health":{"state":"action_required","reason":"paused_after_errors","action":"resume","unavailable":[]}}"#
        let api = ConnectionAPIStub([
            "/api/garmin/status": [.success(connectedBody), .success(expiring)],
            "/api/nightscout/status": [.success(reconnect)],
            "/api/dawarich/status": [.success(paused)],
            "/api/oura/status": [.success(reconnect)]
        ])
        let garmin = store(.garmin, api)
        await garmin.loadStatus()
        #expect(!garmin.needsNewDetails)
        await garmin.loadStatus()
        #expect(garmin.needsNewDetails)
        let nightscout = store(.nightscout, api)
        await nightscout.loadStatus()
        #expect(nightscout.needsNewDetails)
        // Paused, and no route to resume it: connecting again lifts it.
        let dawarich = store(.dawarich, api)
        await dawarich.loadStatus()
        #expect(dawarich.needsNewDetails)
        // A sign-in has its own button for that.
        let oura = store(.oura, api)
        await oura.loadStatus()
        #expect(!oura.needsNewDetails)
    }

    @Test("an answer that arrives after signing out is dropped")
    func signedOut() async {
        let api = ConnectionAPIStub(["/api/garmin/status": [.success(connectedBody)]])
        let stores = ConnectionStores(api: api)
        let garmin = stores[.garmin]
        api.onSend = { _ in await stores.clearOnLogout() }
        await garmin.loadStatus()
        #expect(garmin.status == nil && garmin.error == nil)
        await garmin.syncNow()
        #expect(garmin.syncState == .idle && !garmin.isWorking)
        #expect(await garmin.connect(ConnectionDetails(key: "k")) == false)
        #expect(garmin.status == nil && garmin.error == nil && !garmin.isWorking)
    }

    @Test("one store per provider, the same one every time")
    func stores() {
        let stores = ConnectionStores(api: ConnectionAPIStub())
        for provider in ConnectionProvider.allCases {
            #expect(stores[provider].provider == provider)
            #expect(stores[provider] === stores[provider])
        }
    }
}
