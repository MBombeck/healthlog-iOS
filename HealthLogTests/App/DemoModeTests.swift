// Needs `AppContainer` (app target only).
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// **The demonstration mode ("Try without a server").**
    ///
    /// App Review could not reach any server twice in a row (1.7.1, guideline
    /// 2.1). The demo runs the whole app on an invented account that lives on
    /// the device. These tests pin the three promises it makes:
    ///
    /// 1. **No request reaches the network.** The container's transport ends
    ///    in ``NetworkTrap``, a protocol that records and refuses every request
    ///    that gets past the demo guard. A demo start, a sign-in and a series
    ///    of reads must leave it empty, and a request to any other host fails
    ///    on the device.
    /// 2. **Ending it leaves nothing.** Keychain, defaults, environment,
    ///    feature keys: the state before the demo, and the switch off.
    /// 3. **A real sign-in afterwards sees none of it,** the pattern of
    ///    `LogoutCompletenessTests`: the next account reaches its own server,
    ///    under its own identity, with no key of the demo account left.
    ///
    /// `.serialized`: the demo switch and the container write `.standard`
    /// defaults.
    @MainActor
    @Suite("Demonstration mode", .serialized)
    struct DemoModeTests {
        init() {
            DemoSession.install()
            Self.resetDemoState()
            NetworkTrap.reset()
        }

        // MARK: - 1. No network

        @Test("the demo starts, signs in and reads without a single request reaching the network")
        func demoNeverReachesTheNetwork() async throws {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain)
            defer { Self.resetDemoState() }

            let started = await container.enterDemo()

            #expect(started)
            #expect(DemoMode.isActive)
            #expect(container.authStore.phase.isSignedIn)
            #expect(DemoMode.isDemoAddress(container.environment.baseURL))
            // Reads across the app, all through the container's own client.
            for path in ["/api/auth/me", "/api/medications", "/api/measurements", "/api/dashboard/summary", "/api/version"] {
                let (_, response) = try await demoSession().data(from: DemoMode.baseURL.appending(path: path))
                #expect((response as? HTTPURLResponse)?.statusCode == 200, "\(path) answered on the device")
            }
            #expect(NetworkTrap.requests.isEmpty, "requests that got past the demo guard: \(NetworkTrap.requests)")
            await container.endDemo()
            // Work the demo started and the teardown has not reached yet still
            // stops at the guard.
            _ = try? await demoSession().data(from: DemoMode.baseURL.appending(path: "/api/medications"))
            #expect(NetworkTrap.requests.isEmpty)
        }

        @Test("while the demo runs, any other host fails on the device, for every session the app builds")
        func foreignHostsFailOnTheDevice() async throws {
            DemoMode.setActive(true)
            defer { Self.resetDemoState() }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NetworkTrap.self]
            let session = URLSession(configuration: DemoMode.guarded(configuration))

            await #expect(throws: URLError.self) {
                _ = try await session.data(from: #require(URL(string: "https://example.com/health")))
            }
            await #expect(throws: URLError.self) {
                _ = try await session.data(from: #require(URL(string: "https://relay.healthlog.dev/v1/register")))
            }
            #expect(NetworkTrap.requests.isEmpty)
        }

        @Test("without the demo the guard takes nothing, and the transport behaves as before")
        func guardIsInertOutsideTheDemo() async throws {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NetworkTrap.self]
            let session = URLSession(configuration: DemoMode.guarded(configuration))

            _ = try? await session.data(from: try #require(URL(string: "https://example.com/health")))

            #expect(NetworkTrap.requests == ["example.com/health"])
            let foreign = try #require(URL(string: "https://example.com"))
            #expect(!DemoNetworkGuard.canInit(with: URLRequest(url: foreign)))
            // The demo host never goes to a resolver, demo or not.
            #expect(DemoNetworkGuard.canInit(with: URLRequest(url: DemoMode.baseURL)))
        }

        @Test("the demo switches the store pictures' overlays on, whatever the launch arguments say")
        func demoOverlaysAreCompiledIn() {
            DemoMode.setActive(true)
            defer { Self.resetDemoState() }
            #expect(FixtureSwitches.arguments == FixtureSwitches.demoArguments)
            #expect(FixtureSwitches.isSweepOverlayActive)
            #expect(FixtureSwitches.phase8Scenario == .insightsAccessibility)
        }

        @Test("the demo reads nothing from Apple Health and offers no connection")
        func demoNeverReadsAppleHealth() {
            let defaults = UserDefaults.standard
            let owner = FixtureSwitches.seededUserID
            defaults.set(true, forKey: HKReadinessStore.requestedKey(for: owner))
            DemoMode.setActive(true)
            defer {
                Self.resetDemoState()
                HKReadinessStore.clearPersisted(for: owner)
            }
            #expect(!HealthKitReadPermission.isGranted(userID: owner))
            HealthKitReadPermission.noteAnswered(userID: "someone-else")
            #expect(defaults.object(forKey: HKReadinessStore.requestedKey(for: "someone-else")) == nil)
        }

        @Test("in the demo, the server's own pages stop at the notice; other pages and real accounts open as always")
        func serverPagesStopAtTheNotice() throws {
            defer { Self.resetDemoState() }
            let serverPage = DemoMode.baseURL.appending(path: "/settings/passkeys")
            let source = try #require(URL(string: "https://www.escardio.org/Guidelines"))
            #expect(!DemoNotice.blocks(serverPage), "no demo, no notice")
            #expect(!DemoNotice.intercept())

            DemoMode.setActive(true)
            #expect(DemoNotice.blocks(serverPage))
            #expect(!DemoNotice.blocks(source))
            #expect(DemoNotice.intercept())
        }

        // MARK: - 2. Ending leaves nothing

        @Test("ending the demo removes credentials, address, defaults and the switch")
        func endingRemovesEverything() async {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain)
            defer { Self.resetDemoState() }
            let clock = ContinuousClock()
            var started = false
            let startDuration = await clock.measure { started = await container.enterDemo() }
            #expect(started)
            #expect(startDuration < .seconds(5), "the demo took \(startDuration) to start")
            // Residue of the kind a session leaves: a key the demo wrote, a
            // key of the demo account's partition, the server's feature list.
            UserDefaults.standard.set(true, forKey: "hl.demo.test.residue")
            UserDefaults.standard.set(1, forKey: "hl.demo.test.\(FixtureSwitches.seededUserID)")
            ServerFeatureKeys.record(["daily.asks"])

            let endDuration = await clock.measure { await container.endDemo() }
            #expect(endDuration < .seconds(5), "the demo took \(endDuration) to end")

            #expect(!DemoMode.isActive)
            #expect(container.authStore.phase == .unauthenticated)
            #expect(container.environment.baseURL == nil)
            for key in [
                KeychainKey.authToken, KeychainKey.refreshToken, KeychainKey.userID,
                KeychainKey.userDisplayName, KeychainKey.serverURL, KeychainKey.credentialHostFingerprint,
                KeychainKey.outboxPayloadKey
            ] {
                #expect(keychain.getString(forKey: key) == nil, "keychain still holds \(key)")
            }
            let domain = Self.appDomain()
            #expect(domain["hl.demo.test.residue"] == nil)
            #expect(domain.keys.allSatisfy { !$0.contains(FixtureSwitches.seededUserID) })
            #expect(domain[DemoSession.priorDefaultsKeysKey] == nil)
            #expect(ServerFeatureKeys.storedValue() == nil)
        }

        @Test("sign-out and account deletion inside the demo end it")
        func signOutAndDeletionEndTheDemo() async {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain)
            defer { Self.resetDemoState() }

            #expect(await container.enterDemo())
            #expect(await container.authStore.deleteAccount())
            #expect(!DemoMode.isActive)
            #expect(container.authStore.phase == .unauthenticated)
            #expect(keychain.getString(forKey: KeychainKey.serverURL) == nil)

            #expect(await container.enterDemo())
            await container.authStore.logout()
            #expect(!DemoMode.isActive)
            #expect(container.authStore.phase == .unauthenticated)
            #expect(NetworkTrap.requests.isEmpty)
        }

        @Test("a demo whose end was interrupted is finished at the next launch")
        func halfEndedDemoIsFinishedAtLaunch() {
            defer { Self.resetDemoState() }
            let keychain = InMemoryKeychain()

            // The switch without the address.
            DemoMode.setActive(true)
            #expect(DemoSession.reconcileAtLaunch(keychain: keychain))
            #expect(!DemoMode.isActive)

            // The address and a token without the switch.
            try? keychain.setString(DemoMode.baseURL.absoluteString, forKey: KeychainKey.serverURL)
            try? keychain.setString("demo-token", forKey: KeychainKey.authToken)
            #expect(DemoSession.reconcileAtLaunch(keychain: keychain))
            #expect(keychain.getString(forKey: KeychainKey.serverURL) == nil)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)

            // A real server and no switch: nothing to do.
            try? keychain.setString("https://health.example.com", forKey: KeychainKey.serverURL)
            #expect(!DemoSession.reconcileAtLaunch(keychain: keychain))
            #expect(keychain.getString(forKey: KeychainKey.serverURL) == "https://health.example.com")
        }

        // MARK: - 3. A real sign-in afterwards

        @Test("a real sign-in after the demo reaches its own server and finds nothing of the demo")
        func realSignInAfterTheDemoSeesNothing() async throws {
            let keychain = InMemoryKeychain()
            let container = makeContainer(keychain: keychain)
            defer { Self.resetDemoState() }
            #expect(await container.enterDemo())
            await container.endDemo()

            try await container.adoptServerAddressFromSignIn(NetworkTrap.realServer)
            NetworkTrap.answersRealServer = true
            await container.authStore.login(email: "person@example.com", password: "correct horse")

            #expect(!DemoMode.isActive)
            #expect(container.authStore.phase.isSignedIn)
            #expect(keychain.getString(forKey: KeychainKey.userID) == "real-user")
            #expect(keychain.getString(forKey: KeychainKey.userDisplayName) != "Demo")
            // The sign-in went to the real server, past the inert guard.
            #expect(NetworkTrap.requests.contains("\(NetworkTrap.realServer.host() ?? "")/api/auth/login"))
            #expect(Self.appDomain().keys.allSatisfy { !$0.contains(FixtureSwitches.seededUserID) })
            #expect(ServerFeatureKeys.storedValue() == nil)
        }

        // MARK: - 4. Widgets

        @Test("the demo fills the widgets' App Group snapshot as a sign-in does, and its end empties it")
        func demoFillsAndEmptiesWidgetData() async throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("demo-widgets-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = WidgetSnapshotStore(url: directory.appendingPathComponent(WidgetAppGroup.snapshotFilename))
            let container = makeContainer(keychain: InMemoryKeychain(), widgetSnapshotStore: store)
            defer { Self.resetDemoState() }

            #expect(await container.enterDemo())

            // Written by the time the demo has started, without a screen.
            let filled = try #require(store.read(), "the demo wrote no widget snapshot")
            #expect(filled.compliance.scheduled > 0, "the doses widget would read Nothing due")
            // The doses widget shows a slot from shortly before it is due;
            // the snapshot carries the demo's open slots of the next day for
            // its timeline, whatever the hour the test runs at.
            #expect(filled.nextDose != nil || !filled.upcomingDoses.isEmpty, "no open demo dose reached the widget")
            #expect(filled.generatedAt > .distantPast)

            await container.endDemo()

            #expect(store.read() == .placeholder, "the demo's day stayed on the widgets after it ended")
            #expect(NetworkTrap.requests.isEmpty)
        }

        // MARK: - Helpers

        private func makeContainer(
            keychain: KeychainStoring,
            widgetSnapshotStore: WidgetSnapshotStore = WidgetSnapshotStore()
        ) -> AppContainer {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NetworkTrap.self]
            return AppContainer(
                environment: AppEnvironment(
                    baseURL: nil,
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter(),
                apiSessionConfiguration: configuration,
                widgetSnapshotStore: widgetSnapshotStore
            )
        }

        /// The app's transport shape: guard first, the trap behind it.
        private func demoSession() -> URLSession {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [NetworkTrap.self]
            return URLSession(configuration: DemoMode.guarded(configuration))
        }

        private static func appDomain() -> [String: Any] {
            Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        }

        private static func resetDemoState() {
            DemoSession.wipeDefaults()
            ServerFeatureKeys.forget()
            NetworkTrap.answersRealServer = false
        }
    }

    /// Records every request that reaches it. Refuses all of them, except the
    /// one real server a test switches on.
    final class NetworkTrap: URLProtocol, @unchecked Sendable {
        static let realServer = URL(string: "https://health.example.com")!

        private static let state = Mutex<(requests: [String], answers: Bool)>(([], false))

        static var requests: [String] {
            state.withLock { $0.requests }
        }

        static var answersRealServer: Bool {
            get { state.withLock { $0.answers } }
            set { state.withLock { $0.answers = newValue } }
        }

        static func reset() {
            state.withLock { $0 = ([], false) }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            let url = request.url
            Self.state.withLock { $0.requests.append((url?.host() ?? "") + (url?.path() ?? "")) }
            guard Self.answersRealServer, let url, url.host() == Self.realServer.host(),
                  url.path() == "/api/auth/login",
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                      "Content-Type": "application/json"
                  ]) else
            {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(Self.sessionJSON.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}

        private static var sessionJSON: String {
            let soon = Date.now.addingTimeInterval(3600).formatted(.iso8601)
            let later = Date.now.addingTimeInterval(86400 * 30).formatted(.iso8601)
            return """
            {"data":{"user":{"id":"real-user","email":"person@example.com","username":"person",\
            "displayName":"Person","createdAt":"2024-01-01T00:00:00.000Z"},\
            "token":"real-access","tokenExpiresAt":"\(soon)",\
            "refreshToken":"real-refresh","refreshTokenExpiresAt":"\(later)"}}
            """
        }
    }

    private extension AuthStore.Phase {
        var isSignedIn: Bool {
            switch self {
            case .authenticated, .authenticating: true
            case .unknown, .unauthenticated: false
            }
        }
    }
#endif
