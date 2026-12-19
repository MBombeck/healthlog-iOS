import Foundation
@testable import HealthLog
import Synchronization
import Testing

// swiftlint:disable force_unwrapping

/// #240 — no request leaves for a module that is off, a `403` from a
/// module route reads as "module off", and a cache from a switched-off module
/// asks for nothing until the module is on again.
///
/// Every case runs the real `APIClient` over the stub transport and counts
/// what reaches the wire (the request recorder).
@Suite("Module routes: nothing goes out for a module that is off (#240)", .serialized, .mockURLSession)
struct ModuleRouteGateTests {
    /// One module-bound route of the server (release 1.51.0).
    struct Route: Sendable, CustomTestStringConvertible {
        let path: String
        let modules: Set<ModuleKey>

        init(_ path: String, _ modules: ModuleKey...) {
            self.path = path
            self.modules = Set(modules)
        }

        var testDescription: String {
            path
        }
    }

    /// Every module the server binds a route to, with at least one route
    /// each, including the background ones (cycle day logs from the Apple
    /// Health import, nutrients, workouts, symptoms).
    static let gatedRoutes: [Route] = [
        Route("/api/cycle/day-logs?date=2026-12-01", .cycle),
        Route("/api/cycle/day-logs/bulk", .cycle),
        Route("/api/cycle/calendar", .cycle),
        Route("/api/illness/episodes", .illness),
        Route("/api/symptoms/events", .illness),
        Route("/api/seizures/events", .seizures),
        Route("/api/documents/inbound", .inboundDocuments),
        Route("/api/documents/inbound/d1/lab-values", .inboundDocuments, .labs),
        Route("/api/insights/chat/c1/attachments", .inboundDocuments),
        Route("/api/nutrients/daily", .nutrients),
        Route("/api/nutrition/meals/batch", .nutrients),
        Route("/api/medications/m1/ingredients", .nutrients),
        Route("/api/environment", .environment),
        Route("/api/dawarich/status", .environment),
        Route("/api/mental-health/assessments", .mentalHealth),
        Route("/api/mood/insights", .mood),
        Route("/api/insights/mood-status", .mood),
        Route("/api/sleep/night", .sleep),
        Route("/api/insights/breathing-screening", .sleep),
        Route("/api/workouts", .workouts),
        Route("/api/activity/calendar", .workouts),
        Route("/api/biomarkers/b1/series", .labs),
        Route("/api/insights/labs-changes", .labs),
        Route("/api/gamification/achievements", .achievements),
        Route("/api/timeline", .timeline),
        Route("/api/coach/reminders", .coach),
        Route("/api/coach/about-me", .coach, .insights),
        Route("/api/fhir/Patient", .doctorReport),
        Route("/api/export/health-record", .doctorReport),
        Route("/api/settings/report-schedule", .doctorReport)
    ]

    /// Routes the server answers whatever the map says.
    static let ungatedRoutes = [
        "/api/auth/me", "/api/auth/me/modules", "/api/auth/me/cycle-prefs",
        "/api/mood", "/api/medications", "/api/medications/m1",
        "/api/vaccinations", "/api/imaging", "/api/measurements",
        "/api/insights/derived", "/api/biomarkers", "/api/sleep"
    ]

    // MARK: - Request recorder

    final class Recorder: Sendable {
        private let paths = Mutex<[String]>([])

        var count: Int {
            paths.withLock(\.count)
        }

        var isEmpty: Bool {
            paths.withLock(\.isEmpty)
        }

        func record(_ request: URLRequest) {
            paths.withLock { $0.append(request.url?.path ?? "") }
        }
    }

    private static func allOff(except kept: Set<ModuleKey> = []) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: ModuleKey.allCases.map { ($0.wireKey, kept.contains($0)) })
    }

    private func makeAPI(modules: [String: Bool]?) -> APIClient {
        let env = AppEnvironment(
            baseURL: URL(string: "https://test.healthlog.local")!,
            bundleID: "dev.healthlog.app",
            appVersion: "1.7.1",
            buildNumber: "1"
        )
        let keychain = InMemoryKeychain()
        try? keychain.setString("token", forKey: KeychainKey.authToken)
        return APIClient(
            environment: env,
            keychain: keychain,
            sessionConfiguration: .mock(),
            moduleRoutes: ModuleRouteGate(modules: modules)
        )
    }

    private func install(_ recorder: Recorder, status: Int = 200, body: String = #"{"data":null,"error":null}"#) {
        MockURLProtocol.install { request in
            recorder.record(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (response, Data(body.utf8))
        }
    }

    /// A `GET` of `path`, its `?a=b` part sent as the query.
    private func get(_ api: APIClient, _ path: String) async throws {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        var query: [(String, String)] = []
        if parts.count > 1 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map(String.init)
                query.append((kv[0], kv.count > 1 ? kv[1] : ""))
            }
        }
        try await api.sendVoid(.get(parts[0], query: query))
    }

    // MARK: - Route table

    @Test("The route table names the server's module for every gated route", arguments: gatedRoutes)
    func tableNamesModule(route: Route) {
        #expect(Set(ModuleRouteGate.modules(for: route.path)) == route.modules)
    }

    @Test("Routes the server answers in any case name no module", arguments: ungatedRoutes)
    func tableLeavesUngated(path: String) {
        #expect(ModuleRouteGate.modules(for: path).isEmpty)
    }

    // MARK: - Zero requests while off

    @Test("A module that is off: the request never reaches the wire", arguments: gatedRoutes)
    func offSendsNothing(route: Route) async throws {
        let recorder = Recorder()
        install(recorder)
        // Only one of the route's modules off is enough.
        let off = try #require(route.modules.min { $0.rawValue < $1.rawValue })
        let api = makeAPI(modules: [off.wireKey: false])
        await #expect(throws: HLError.moduleDisabled(off.wireKey)) {
            try await get(api, route.path)
        }
        #expect(recorder.isEmpty)
    }

    @Test("Every other module off: the route's own module on still asks", arguments: gatedRoutes)
    func onSendsOnce(route: Route) async throws {
        let recorder = Recorder()
        install(recorder)
        let api = makeAPI(modules: Self.allOff(except: route.modules))
        try await get(api, route.path)
        #expect(recorder.count == 1)
    }

    @Test("Every module off: an ungated route still asks", arguments: ungatedRoutes)
    func ungatedAlwaysAsks(path: String) async throws {
        let recorder = Recorder()
        install(recorder)
        let api = makeAPI(modules: Self.allOff())
        try await get(api, path)
        #expect(recorder.count == 1)
    }

    @Test("No map, or a key the map does not name, is on")
    func absentIsOn() async throws {
        let recorder = Recorder()
        install(recorder)
        try await get(makeAPI(modules: nil), "/api/cycle/calendar")
        try await get(makeAPI(modules: ["mood": false]), "/api/cycle/calendar")
        #expect(recorder.count == 2)
    }

    @Test("A write and a stream are refused the same way")
    func writesAndStreamsToo() async throws {
        let recorder = Recorder()
        install(recorder)
        let api = makeAPI(modules: ["cycle": false, "inboundDocuments": false])
        let write: APIRequest<EmptyPayload> = try .post("/api/cycle/period", body: ["action": "start"])
        await #expect(throws: HLError.moduleDisabled("cycle")) { try await api.sendVoid(write) }
        let stream: APIRequest<Data> = .get("/api/documents/inbound/d1/chat")
        await #expect(throws: HLError.moduleDisabled("inboundDocuments")) { _ = try await api.streamLines(stream) }
        #expect(recorder.isEmpty)
    }

    // MARK: - 403 reads as "module off"

    @Test("403 cycle.disabled names the cycle module, once, without a retry")
    func cycleDisabledIsModuleOff() async throws {
        let recorder = Recorder()
        install(
            recorder,
            status: 403,
            body: #"{"data":null,"error":"Cycle tracking is not enabled","meta":{"errorCode":"cycle.disabled"}}"#
        )
        let api = makeAPI(modules: nil)
        let heard = Heard()
        await api.setModuleDisabledHandler { module in heard.append(module) }
        do {
            try await get(api, "/api/cycle/day-logs?date=2026-12-01")
            Issue.record("a 403 must throw")
        } catch {
            #expect(error as? HLError == .moduleDisabled("cycle"))
            #expect(CycleRepository.isCycleDisabled(error))
        }
        #expect(recorder.count == 1, "a 403 is not retried")
        try await waitUntil { heard.values == ["cycle"] }
        #expect(heard.values == ["cycle"])
    }

    @Test("403 seizures.disabled names the seizure module")
    func seizuresDisabledIsModuleOff() async {
        let recorder = Recorder()
        install(
            recorder,
            status: 403,
            body: #"{"data":null,"error":"Seizure diary is off","meta":{"errorCode":"seizures.disabled","module":"seizures"}}"#
        )
        await #expect(throws: HLError.moduleDisabled("seizures")) {
            try await get(makeAPI(modules: nil), "/api/seizures/events")
        }
        #expect(recorder.count == 1)
    }

    @Test("Any other 403 stays a server refusal")
    func otherForbiddenIsNotModuleOff() {
        #expect(APIClient.disabledModule(errorCode: "sharing.not_permitted", module: nil) == nil)
        #expect(APIClient.disabledModule(errorCode: "module.disabled", module: nil) == nil)
        #expect(APIClient.disabledModule(errorCode: "cycle.disabled", module: nil) == "cycle")
        #expect(APIClient.disabledModule(errorCode: "illness.disabled", module: "illness") == "illness")
    }

    @Test("Wired to the module map: a 403 turns the module off and the next request stays home")
    @MainActor
    func refusalClosesTheRoute() async throws {
        let recorder = Recorder()
        install(
            recorder,
            status: 403,
            body: #"{"data":null,"error":"Cycle tracking is not enabled","meta":{"errorCode":"cycle.disabled"}}"#
        )
        let api = makeAPI(modules: nil)
        let gate = ModuleGate(modules: ["cycle": true])
        AppContainer.wireModuleDisabledMirror(apiClient: api, gate: gate)
        try await waitUntil { await api.onModuleDisabled != nil }

        await #expect(throws: HLError.moduleDisabled("cycle")) { try await get(api, "/api/cycle/calendar") }
        try await waitUntil { await MainActor.run { !gate.isEnabled(.cycle) } }
        #expect(gate.isEnabled(.cycle) == false, "the module state follows the 403")
        #expect(api.moduleRoutes.isOff(.cycle))

        // The background import asks again: nothing goes out.
        await #expect(throws: HLError.moduleDisabled("cycle")) { try await get(api, "/api/cycle/day-logs?date=2026-12-01") }
        #expect(recorder.count == 1)

        // Switched on again (the next `/api/auth/me`): the app asks as usual.
        install(recorder)
        gate.apply(modules: ["cycle": true])
        try await get(api, "/api/cycle/calendar")
        #expect(recorder.count == 2)
    }

    @Test("A 403 for a module already off keeps the reason the map gave")
    @MainActor
    func repeatedRefusalKeepsReason() {
        let gate = ModuleGate(modules: ["cycle": false], moduleAccess: ["cycle": .disabled])
        gate.applyDisabled(wireKey: "cycle")
        #expect(gate.accessState(.cycle) == .disabled)
    }

    // MARK: - Update path

    @Test("A cached answer of a module switched off since asks for nothing; on again, it loads")
    func cacheOfSwitchedOffModule() async throws {
        let recorder = Recorder()
        install(recorder, body: #"{"data":{"symptoms":[{"key":"fresh","custom":true}]},"error":null}"#)
        let cache = try SWRCache(modelContainer: SWRCache.makeInMemory())
        let stale = Data(#"{"symptoms":[{"key":"cached","custom":true}]}"#.utf8)
        try await cache.write(.cycleCustomSymptoms, payload: stale, at: Date().addingTimeInterval(-3600))
        let swr = SWRCoordinator(cache: cache, reachability: OnlineReachability())
        let api = makeAPI(modules: ["cycle": false])
        let repo = try CycleRepository(api: api, outbox: OutboxQueue(inMemory: true), swr: swr)

        await #expect(throws: HLError.moduleDisabled("cycle")) { _ = try await repo.customSymptoms() }
        #expect(recorder.isEmpty, "the stale row of a module that is off triggers no refresh")

        api.moduleRoutes.update(modules: ["cycle": true])
        let symptoms = try await repo.customSymptoms()
        #expect(symptoms.map(\.key) == ["fresh"])
        #expect(recorder.count == 1)
    }

    @Test("A cold start is gated from the App Group copy of the last map")
    func launchMapFromMirror() throws {
        let suite = "test.module-routes.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mirror = ModuleStateMirror(defaults: defaults)
        #expect(ModuleStateMirror.launchModules(environment: [:], mirror: mirror) == nil, "no copy: all on")
        mirror.write(modules: ["cycle": false, "mood": true])
        let gate = ModuleRouteGate(modules: ModuleStateMirror.launchModules(environment: [:], mirror: mirror))
        #expect(gate.isOff(.cycle))
        #expect(!gate.isOff(.mood))
        let underTest = ["XCTestConfigurationFilePath": "/x"]
        #expect(ModuleStateMirror.launchModules(environment: underTest, mirror: mirror) == nil)
    }

    // MARK: - Helpers

    final class Heard: Sendable {
        private let storage = Mutex<[String]>([])

        var values: [String] {
            storage.withLock { $0 }
        }

        func append(_ value: String) {
            storage.withLock { $0.append(value) }
        }
    }

    private struct OnlineReachability: ReachabilityProviding {
        var isOnlineStream: AsyncStream<Bool> {
            get async { AsyncStream { $0.yield(true)
                $0.finish()
            } }
        }

        func isCurrentlyOnline() async -> Bool {
            true
        }
    }

    private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
        for _ in 0 ..< 100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
