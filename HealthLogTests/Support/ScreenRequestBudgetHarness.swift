// Hosts real screens in the test scene; the SPM library build has no app
// scene and no hermetic fixtures.
#if !SWIFT_PACKAGE && canImport(UIKit) && DEBUG

    import Foundation
    @testable import HealthLog
    import SwiftUI
    import Testing
    import UIKit

    // swiftlint:disable force_unwrapping

    /// What one screen event cost.
    struct ScreenEventCost {
        let requests: [String]
        let stall: MainThreadStallProbe.Reading
        /// Per route: when it was first asked for after the event began, and
        /// the size of the fixture answer.
        var detail: [String: (afterMillis: Int, bytes: Int)] = [:]

        /// Route and count, most asked first.
        var grouped: [(String, Int)] {
            Dictionary(grouping: requests, by: { $0 }).map { ($0.key, $0.value.count) }
                .sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        }

        /// The routes asked more than once.
        var repeated: [String] {
            grouped.filter { $0.1 > 1 }.map(\.0)
        }
    }

    /// The tab and scene phase the host shows, driven by the test.
    @MainActor
    @Observable
    final class ScreenBudgetStage {
        var tab = 0
        var phase: ScenePhase = .active
    }

    /// A screen as the shell hosts it: one tab of a `TabView`, the stores of
    /// the app root in the environment.
    private struct ScreenBudgetHost: View {
        let container: AppContainer
        @Bindable var stage: ScreenBudgetStage
        let renderCounter: InsightsRenderCounter
        let screen: AnyView
        /// The whole app root brings its own tabs: no tab around it.
        let bare: Bool

        var body: some View {
            Group {
                if bare {
                    screen
                } else {
                    TabView(selection: $stage.tab) {
                        Tab("Screen", systemImage: "chart.xyaxis.line", value: 0) {
                            screen
                        }
                        Tab("Other", systemImage: "house", value: 1) {
                            Color.clear
                        }
                    }
                }
            }
            .environment(\.scenePhase, stage.phase)
            // This host's own counter: what another test's host renders at
            // the same time is not counted here.
            .environment(\.insightsRenderCounter, renderCounter)
            .modifier(ScreenBudgetEnvironment(container: container))
        }
    }

    /// **The rig behind every request-budget test (#204).**
    ///
    /// A real ``AppContainer`` signed in against a counting fake server that
    /// answers from the hermetic fixtures (thirty days of readings for eight
    /// metrics), and one screen hosted in a window the way the shell hosts a
    /// tab. A test walks screen events through ``measure(_:_:)`` and reads
    /// what each one asked the server for and how long the main thread stood.
    @MainActor
    final class ScreenBudgetRig {
        let container: AppContainer
        let stage: ScreenBudgetStage
        /// The body runs of the Insights pages this rig hosts, and of no
        /// other host's.
        let renderCounter = InsightsRenderCounter()
        private let recorder: ScreenRequestRecorder
        private let stalls: MainThreadStallProbe
        private let window: UIWindow
        private let host: UIViewController
        private let previousFeatureKeys: String?
        private(set) var report: [(String, ScreenEventCost)] = []

        /// - Parameter features: the `/api/version` capability keys of the
        ///   server; empty is a 1.49 server (no chart context, no morning read).
        /// - Parameter rewrite: changes the fixture answer of a path before it
        ///   goes out (a newer server's field on an old fixture).
        /// - Parameter bare: hosts the view as it is, without the rig's tab
        ///   around it (the app root, which brings the shell's own tabs), and
        ///   counts the session bootstrap with the opening, as a launch does.
        /// - Parameter beforeHosting: runs once the session is signed in and
        ///   before the view comes up, counted with the opening (the launch
        ///   warm-ups `HealthLogApp` starts after the session bootstrap).
        init(
            features: [String] = [],
            rewrite: (@Sendable (_ path: String, _ body: Data) -> Data)? = nil,
            bare: Bool = false,
            beforeHosting: (@MainActor (AppContainer) async -> Void)? = nil,
            screen: @escaping () -> some View
        ) async throws {
            let recorder = ScreenRequestRecorder()
            let stage = ScreenBudgetStage()
            let stalls = MainThreadStallProbe()
            self.recorder = recorder
            self.stage = stage
            self.stalls = stalls
            // A host of its own: a rig torn down a moment ago keeps loading in
            // the background (its container lives on until its tasks end) and
            // asks the same fake server. Only this rig's host is counted, so
            // what one rig measures never depends on how fast the one before
            // it wound down.
            let ownHost = "screen-budget-\(UUID().uuidString.prefix(8).lowercased()).healthlog.local"
            MockURLProtocol.install { request in
                Self.answer(request, recorder: recorder, countedHost: ownHost, rewrite: rewrite)
            }
            previousFeatureKeys = UserDefaults.standard.string(forKey: ServerFeatureKeys.defaultsKey)
            if features.isEmpty { ServerFeatureKeys.forget() } else { ServerFeatureKeys.record(features) }

            let base = "https://\(ownHost)"
            let keychain = InMemoryKeychain()
            try keychain.setString(base, forKey: KeychainKey.serverURL)
            try keychain.setString("budget-bearer-token", forKey: KeychainKey.authToken)
            try keychain.setString("budget-user", forKey: KeychainKey.userID)
            let container = AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: base),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "1.7.0",
                    buildNumber: "1"
                ),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: .mock()
            )
            self.container = container
            // The cache is the test host's own file; a row from another run
            // would hide the request a test counts.
            await container.swr.invalidateAll()
            await container.authStore.bootstrap()
            guard case .authenticated = container.authStore.phase else {
                throw ScreenBudgetRigError.notSignedIn
            }
            let scene = try #require(
                UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
                "the test host has no window scene"
            )
            let host = UIHostingController(
                rootView: ScreenBudgetHost(
                    container: container,
                    stage: stage,
                    renderCounter: renderCounter,
                    screen: AnyView(screen()),
                    bare: bare
                )
            )
            self.host = host
            let window = UIWindow(windowScene: scene)
            self.window = window
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            // The app root is a launch: the session bootstrap's own reads
            // count with it. A screen's opening starts here.
            if !bare { recorder.mark() }
            stalls.start()
            await beforeHosting?(container)
            window.rootViewController = host
            window.isHidden = false
        }

        /// The fake server: counts the request and answers from the fixtures.
        private nonisolated static func answer(
            _ request: URLRequest,
            recorder: ScreenRequestRecorder,
            countedHost: String,
            rewrite: (@Sendable (String, Data) -> Data)? = nil
        ) -> (HTTPURLResponse, Data?) {
            let url = request.url!
            let method = request.httpMethod ?? "GET"
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            var (status, body) = seriesKindsAnswer(path: url.path, query: query)
                ?? emptySeriesAnswer(path: url.path, query: query)
                ?? emptyObjectAnswer(path: url.path)
                ?? SweepFixtures.response(forPath: url.path, method: method, query: query)
                ?? HermeticFixtures.response(forPath: url.path, method: method, query: query)
            if let rewrite { body = rewrite(url.path, body) }
            if url.host == countedHost { recorder.record(method: method, url: url, bytes: body.count) }
            return (
                HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!,
                body
            )
        }

        /// `?kind=a` for a kind the fixtures hold no series of: the empty
        /// series the server answers. The fixtures' catch-all `[]` is not a
        /// series; it failed to decode, was never cached, and whoever asked
        /// next asked the server again, so the count of a kind without
        /// readings hung on which reader came while the first was on the wire.
        private nonisolated static func emptySeriesAnswer(path: String, query: [URLQueryItem]) -> (Int, Data)? {
            guard path == "/api/measurements/series",
                  let kind = query.first(where: { $0.name == "kind" })?.value else { return nil }
            if let (status, body) = SweepFixtures.response(forPath: path, method: "GET", query: query),
               status == 200, let text = String(data: body, encoding: .utf8), text.contains("\"points\"")
            {
                return nil
            }
            return (200, Data(emptySeries(kind: kind).utf8))
        }

        /// The empty answers the server sends for an account without
        /// targets, device events or a saved medication list layout. The
        /// fixtures' catch-all `[]` is not
        /// one: it failed to decode, nothing was cached, and the next reader
        /// asked again, so the launch and Insights each counted a read the
        /// app never sends twice against a real server.
        private nonisolated static func emptyObjectAnswer(path: String) -> (Int, Data)? {
            let body = switch path {
            case "/api/insights/targets":
                #"{"targets":[],"pageSummary":{"targetsMetThisWeek":0,"totalTargets":0,"streakHighlight":null}}"#
            case "/api/insights/rhythm-events":
                #"{"events":[],"hasEvents":false}"#
            case "/api/medications/layout":
                #"{"version":1,"view":"cards","order":[],"updatedAt":null}"#
            default:
                nil as String?
            }
            return body.map { (200, Data($0.utf8)) }
        }

        private nonisolated static func emptySeries(kind: some StringProtocol) -> String {
            #"{"kind":"\#(kind)","unit":null,"points":[],"stats":{"mean":0,"min":0,"max":0,"stdDev":0,"count":0}}"#
        }

        /// Server 1.50: `?kinds=a,b` answered as `series[]` in the order
        /// asked, each entry the fixture's own answer for that kind; a kind
        /// the fixtures do not know comes back empty.
        private nonisolated static func seriesKindsAnswer(path: String, query: [URLQueryItem]) -> (Int, Data)? {
            guard path == "/api/measurements/series",
                  let kinds = query.first(where: { $0.name == "kinds" })?.value else { return nil }
            let rest = query.filter { $0.name != "kinds" }
            let entries = kinds.split(separator: ",").map { kind -> String in
                let single = rest + [URLQueryItem(name: "kind", value: String(kind))]
                if let (status, body) = SweepFixtures.response(forPath: path, method: "GET", query: single),
                   status == 200, let text = String(data: body, encoding: .utf8), text.contains("\"points\"")
                {
                    return text
                }
                return emptySeries(kind: kind)
            }
            return (200, Data(#"{"series":[\#(entries.joined(separator: ","))]}"#.utf8))
        }

        func tearDown() {
            stalls.stop()
            window.isHidden = true
            if let previousFeatureKeys {
                UserDefaults.standard.set(previousFeatureKeys, forKey: ServerFeatureKeys.defaultsKey)
            } else {
                ServerFeatureKeys.forget()
            }
        }

        /// The cost of the first appearance: everything since the window
        /// came up.
        func measureOpen(_ name: String = "open") async throws -> ScreenEventCost {
            try await settle()
            return note(name)
        }

        /// The cost of the first appearance, taken once `loaded` holds and
        /// the screen has settled after it. A test whose claim needs a load
        /// to have run to its end waits on the state that says so, not on a
        /// quiet spell on the wire: a slow runner then takes longer, it does
        /// not measure less. The deadline only ends a wait that would never
        /// end; it does not decide the result.
        func measureOpen(
            _ name: String = "open",
            until loaded: @MainActor (ScreenBudgetRig) -> Bool
        ) async throws -> ScreenEventCost {
            let deadline = ContinuousClock.now + .seconds(120)
            while !loaded(self) {
                guard ContinuousClock.now < deadline else { throw ScreenBudgetRigError.neverLoaded(name) }
                host.view.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(50))
            }
            try await settle()
            return note(name)
        }

        /// Whether a request whose route starts with `prefix` was answered
        /// since the last mark.
        func asked(_ prefix: String) -> Bool {
            recorder.sinceMark().contains { $0.hasPrefix(prefix) }
        }

        /// Runs `action`, lets the screen settle and returns what it cost.
        func measure(_ name: String, _ action: () -> Void) async throws -> ScreenEventCost {
            recorder.mark()
            stalls.mark()
            action()
            try await settle()
            return note(name)
        }

        /// The usual walk of a tab: open it, leave it and come back, send the
        /// app to the background and bring it forward again.
        func walkTab() async throws -> TabWalk {
            let open = try await measureOpen()
            _ = try await measure("leave the tab") { stage.tab = 1 }
            let tabReturn = try await measure("return to the tab") { stage.tab = 0 }
            _ = try await measure("background") { stage.phase = .background }
            let foreground = try await measure("foreground") { stage.phase = .active }
            return TabWalk(open: open, tabReturn: tabReturn, foreground: foreground)
        }

        func printReport(_ prefix: String) {
            for (name, cost) in report {
                print(
                    "\(prefix) \(name): \(cost.requests.count) requests, main stall max \(cost.stall.maxMillis) ms, over-frame \(cost.stall.overFrameMillis) ms"
                )
                for (route, count) in cost.grouped {
                    let detail = cost.detail[route]
                    print("\(prefix)     \(count)x \(route) | t+\(detail?.afterMillis ?? -1) ms | \(detail?.bytes ?? 0) B")
                }
            }
        }

        private func note(_ name: String) -> ScreenEventCost {
            let cost = ScreenEventCost(
                requests: recorder.sinceMark(),
                stall: stalls.sinceMark(),
                detail: recorder.detail()
            )
            report.append((name, cost))
            return cost
        }

        /// Lets the screen run until the server has been quiet for a moment.
        private func settle() async throws {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            let started = Date()
            try await Task.sleep(for: .milliseconds(700))
            while Date().timeIntervalSince(started) < 8 {
                if Date().timeIntervalSince(recorder.lastRequestAt()) > 0.9 { break }
                try await Task.sleep(for: .milliseconds(150))
            }
            host.view.layoutIfNeeded()
        }
    }

    /// What the usual walk of a tab cost.
    struct TabWalk {
        let open: ScreenEventCost
        let tabReturn: ScreenEventCost
        let foreground: ScreenEventCost
    }

    enum ScreenBudgetRigError: Error {
        case notSignedIn
        case neverLoaded(String)
    }

    /// The stores `HealthLogApp` puts into the environment, as far as the
    /// Insights tab and what it pushes read them.
    private struct ScreenBudgetEnvironment: ViewModifier {
        let container: AppContainer

        func body(content: Content) -> some View {
            content
                .modifier(Core(container: container))
                .modifier(ServerStats(container: container))
                .modifier(Account(container: container))
                .environment(container.appRouter)
                .environment(\.appContainer, container)
        }

        private struct Core: ViewModifier {
            let container: AppContainer

            func body(content: Content) -> some View {
                content
                    .environment(container.authStore)
                    .environment(container.backendAvailability)
                    .environment(container.dashboardStore)
                    .environment(container.dashboardLayoutStore)
                    .environment(container.measurementsStore)
                    .environment(container.medicationsStore)
                    .environment(container.deliveryPreferencesStore)
                    .environment(container.moodStore)
                    .environment(container.moodTagCatalogStore)
                    .environment(container.moodTagManagementStore)
                    .environment(container.insightsStore)
                    .environment(container.dailyBriefingStore)
                    .environment(container.healthScoreStore)
                    .environment(container.achievementsStore)
                    .environment(container.settingsStore)
                    .environment(container.measurementRemindersStore)
                    .environment(container.aiProviderStore)
                    .environment(container.chartsStore)
                    .environment(container.disclaimerAckStore)
                    .environment(container.diabetesStore)
                    .environment(container.hkReadinessStore)
                    .environment(\.deviceProfile, container.deviceProfile)
                    .environment(container.wellnessCardVisibilityStore)
                    .environment(container.insightsLayoutStore)
                    .environment(container.celebrationCoordinator)
                    .environment(container.liveHealthKitTodayStore)
            }
        }

        private struct Account: ViewModifier {
            let container: AppContainer

            func body(content: Content) -> some View {
                content
                    .environment(container.doctorReportStore)
                    .environment(container.localDoctorReportStore)
                    .environment(container.injectionSitePrefsStore)
                    .environment(container.passkeyManagementStore)
                    .environment(container.accountSecurityStore)
                    .environment(container.sessionsStore)
                    .environment(container.mfaEnrollmentGateStore)
                    .environment(container.withingsIntegrationStore)
                    .environment(container.whoopIntegrationStore)
                    .environment(container.ouraIntegrationStore)
                    .environment(container.polarIntegrationStore)
                    .environment(container.fitbitIntegrationStore)
                    .environment(container.stravaIntegrationStore)
                    .environment(container.nightscoutIntegrationStore)
                    .environment(container.avatarStore)
            }
        }

        private struct ServerStats: ViewModifier {
            let container: AppContainer

            func body(content: Content) -> some View {
                content
                    .environment(container.serverStatsStores.syncState)
                    .environment(container.serverStatsStores.workouts)
                    .environment(container.serverStatsStores.personalRecords)
                    .environment(container.serverStatsStores.insightsTargets)
                    .environment(container.serverStatsStores.sourcePriority)
                    .environment(container.serverStatsStores.userThresholds)
                    .environment(container.serverStatsStores.rhythmEvents)
                    .environment(container.serverStatsStores.derivedMetrics)
                    .environment(container.serverStatsStores.intradayPulse)
                    .environment(container.serverStatsStores.ecg)
                    .environment(container.serverStatsStores.dailyDigest)
                    .environment(container.serverStatsStores.correlationsDiscovery)
                    .environment(container.serverStatsStores.narrative)
                    .environment(container.serverStatsStores.moodRelations)
                    .environment(container.serverStatsStores.recovery)
                    .environment(container.serverStatsStores.clinicalSignals)
            }
        }
    }

    /// Every request the fake server answered, in order, as `METHOD path?query`.
    final class ScreenRequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        private var markIndex = 0
        private var last = Date.distantPast
        private var markedAt = Date()
        private var firstSeen: [String: TimeInterval] = [:]
        private var sizes: [String: Int] = [:]

        func record(method: String, url: URL, bytes: Int) {
            let query = url.query.map { "?\($0)" } ?? ""
            lock.withLock {
                let route = "\(method) \(url.path)\(query)"
                all.append(route)
                last = Date()
                if firstSeen[route] == nil { firstSeen[route] = last.timeIntervalSince(markedAt) }
                sizes[route] = bytes
            }
        }

        /// For each route since the mark: milliseconds after the mark it was
        /// first asked for, and the size of its fixture answer in bytes.
        func detail() -> [String: (afterMillis: Int, bytes: Int)] {
            lock.withLock {
                firstSeen.reduce(into: [:]) { $0[$1.key] = (Int($1.value * 1000), sizes[$1.key] ?? 0) }
            }
        }

        func mark() {
            lock.withLock {
                markIndex = all.count
                markedAt = Date()
                firstSeen = [:]
            }
        }

        func sinceMark() -> [String] {
            // The one-time Apple Health history backfill (`sourceEq`) starts
            // with the first measurements read of a new account and belongs
            // to no screen.
            lock.withLock { all[markIndex...].filter { !$0.contains("sourceEq=") } }
        }

        func lastRequestAt() -> Date {
            lock.withLock { last }
        }
    }

    /// How long the main thread kept a waiting block from running: a block is
    /// posted to it every four milliseconds from a background thread, and the
    /// time each one waited is the stall at that moment.
    final class MainThreadStallProbe: @unchecked Sendable {
        struct Reading {
            /// The longest single wait.
            let maxMillis: Int
            /// The time spent in waits longer than one frame (16 ms).
            let overFrameMillis: Int
        }

        private let lock = NSLock()
        private var running = false
        private var maxWait: TimeInterval = 0
        private var overFrame: TimeInterval = 0

        func start() {
            lock.withLock { running = true }
            let thread = Thread { [weak self] in
                while let self, lock.withLock({ self.running }) {
                    let posted = CFAbsoluteTimeGetCurrent()
                    DispatchQueue.main.async {
                        let waited = CFAbsoluteTimeGetCurrent() - posted
                        self.lock.withLock {
                            self.maxWait = max(self.maxWait, waited)
                            if waited > 0.016 { self.overFrame += 0.004 }
                        }
                    }
                    usleep(4000)
                }
            }
            thread.start()
        }

        func stop() {
            lock.withLock { running = false }
        }

        func mark() {
            lock.withLock {
                maxWait = 0
                overFrame = 0
            }
        }

        func sinceMark() -> Reading {
            lock.withLock {
                Reading(maxMillis: Int(maxWait * 1000), overFrameMillis: Int(overFrame * 1000))
            }
        }
    }

    // swiftlint:enable force_unwrapping

#endif
