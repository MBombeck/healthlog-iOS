// BUGHUNT-2-AUTH (Stufe G): one failing-first test per finding.
//
// Every test here drives the real `APIClient`, `AuthService` and `AuthStore`
// and uses only API that existed before the fixes, so each one ran red against
// the unfixed code first. The contract details of the new surfaces (the 1.50
// enrolment field, the notices, the intent cache) live in
// `AuthBugHuntContractTests`.

// swiftlint:disable force_unwrapping file_length type_body_length

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Network
    import Testing
    #if canImport(AuthenticationServices)
        import AuthenticationServices
    #endif

    @Suite("BUGHUNT-2-AUTH: failing-first", .serialized, .mockURLSession)
    struct AuthBugHuntTests {
        // MARK: - Fixtures

        final class NoopPasskey: PasskeyServiceProtocol, @unchecked Sendable {
            @MainActor func register(
                challenge _: String, rpId _: String, rpName _: String,
                userID _: String, userName _: String, displayName _: String,
                anchor _: ASPresentationAnchorProvider
            ) async throws -> PasskeyRegistration {
                throw HLError.unknown("noop")
            }

            @MainActor func assert(
                challenge _: String, rpId _: String, allowCredentialIDs _: [String],
                anchor _: ASPresentationAnchorProvider
            ) async throws -> PasskeyAssertion {
                throw HLError.unknown("noop")
            }
        }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func bump() {
                lock.withLock { value += 1 }
            }

            var hits: Int {
                lock.withLock { value }
            }
        }

        static let serverA = URL(string: "https://a.healthlog.local")!
        static let serverB = URL(string: "https://b.healthlog.local")!

        static func environment(_ url: URL) -> AppEnvironment {
            AppEnvironment(baseURL: url, bundleID: "dev.healthlog.app", appVersion: "0.1.0", buildNumber: "1")
        }

        static func response(_ request: URLRequest, _ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
            (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        static let probe = APIRequest<EmptyPayload>(method: .get, path: "/api/settings", maxRetries: 0)

        // MARK: - 1. The server's session cookie is never kept or sent back

        /// A real HTTP exchange over loopback: `MockURLProtocol` never touches
        /// the cookie store, so only a socket shows what URLSession does.
        @Test("1: a Set-Cookie from one answer never rides the next request")
        func sessionCookieIsNeverSentBack() async throws {
            let server = try await LoopbackHTTPServer.start()
            defer { server.stop() }
            let base = try #require(URL(string: "http://127.0.0.1:\(server.port)"))
            defer {
                for cookie in HTTPCookieStorage.shared.cookies(for: base) ?? [] {
                    HTTPCookieStorage.shared.deleteCookie(cookie)
                }
            }
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-of-a", forKey: KeychainKey.authToken)
            let api = APIClient(environment: Self.environment(base), keychain: keychain, sessionConfiguration: .default)

            try await api.sendVoid(Self.probe)
            try await api.sendVoid(Self.probe)

            let seen = server.requests
            #expect(seen.count == 2)
            #expect(seen.allSatisfy { $0.cookie == nil }, "no request may carry a cookie")
            #expect(seen.allSatisfy { $0.authorization == "Bearer bearer-of-a" })
            #expect((HTTPCookieStorage.shared.cookies(for: base) ?? []).isEmpty, "the jar stays empty")
        }

        // MARK: - 2. A client of the previous server keeps the new session

        @Test("2: a client still built for the old address leaves the new server's session alone")
        func staleClientKeepsTheNewSession() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString(Self.serverB.absoluteString, forKey: KeychainKey.serverURL)
            try keychain.setString("bearer-of-b", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-of-b", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-b", forKey: KeychainKey.userID)
            try keychain.setString(
                #require(CredentialHostBinding.fingerprint(of: Self.serverB)),
                forKey: KeychainKey.credentialHostFingerprint
            )
            let authorizations = HeaderLog()
            MockURLProtocol.install { request in
                authorizations.record(request.value(forHTTPHeaderField: "Authorization"))
                return Self.response(request, 200, #"{"data":{}}"#)
            }
            let signOuts = Counter()
            let staleClient = APIClient(
                environment: Self.environment(Self.serverA),
                keychain: keychain,
                sessionConfiguration: .mock(),
                onUnauthorized: { signOuts.bump() }
            )

            try await staleClient.sendVoid(Self.probe)

            #expect(authorizations.values == [nil], "the old server gets no bearer")
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-b")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == "refresh-of-b")
            #expect(keychain.getString(forKey: KeychainKey.credentialHostFingerprint) != nil)
            #expect(signOuts.hits == 0)
        }

        // MARK: - 3. A bearer without a refresh token ends on a session 401

        private func unrenewableSession(errorCode: String?) async throws -> Int {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-only", forKey: KeychainKey.authToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            let meta = errorCode.map { #","meta":{"errorCode":"\#($0)"}"# } ?? ""
            MockURLProtocol.install { request in
                Self.response(request, 401, #"{"data":null,"error":"Unauthorized"\#(meta)}"#)
            }
            let signOuts = Counter()
            let api = APIClient(
                environment: Self.environment(Self.serverA),
                keychain: keychain,
                sessionConfiguration: .mock(),
                onUnauthorized: { signOuts.bump() }
            )
            let auth = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())
            await api.setRefreshHandler { await auth.refresh() }
            await #expect(throws: HLError.unauthorized) { try await api.sendVoid(Self.probe) }
            return signOuts.hits
        }

        @Test("3: no refresh token and 401 auth.token.expired signs out exactly once")
        func unrenewableSessionSignsOut() async throws {
            #expect(try await unrenewableSession(errorCode: "auth.token.expired") == 1)
        }

        @Test("3: a 401 without a session code keeps the old behaviour (no sign-out)")
        func uncodedUnauthorizedStaysTransient() async throws {
            #expect(try await unrenewableSession(errorCode: nil) == 0)
        }

        // MARK: - 4. Sign-out does not wait for the server

        @MainActor
        @Test("4: a revoke that never answers leaves the device signed out within a second")
        func logoutDoesNotWaitForTheRevoke() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            HangingURLProtocol.handler = { request in
                // The revoke hangs; everything else answers at once.
                request.url?.path == "/api/auth/refresh" ? nil : (404, #"{"data":null,"error":"Not found"}"#)
            }
            defer { HangingURLProtocol.handler = nil }
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [HangingURLProtocol.self]
            let api = APIClient(
                environment: Self.environment(Self.serverA),
                keychain: keychain,
                sessionConfiguration: configuration
            )
            let auth = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())
            let store = AuthStore(auth: auth, keychain: keychain, defaults: Self.freshDefaults())
            store.setPhaseForTesting(.authenticated(User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: nil)))

            let started = ContinuousClock.now
            let logout = Task { await store.logout() }
            while ContinuousClock.now - started < .seconds(1) {
                if store.phase == .unauthenticated { break }
                try await Task.sleep(for: .milliseconds(20))
            }

            #expect(store.phase == .unauthenticated)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == nil)
            logout.cancel()
        }

        // MARK: - 5. The web-deletion marker expires

        static func freshDefaults() -> UserDefaults {
            let suite = "auth-bughunt.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.removePersistentDomain(forName: suite)
            return defaults
        }

        @MainActor
        private func storeWithSession(defaults: UserDefaults, status: Int) throws -> (AuthStore, InMemoryKeychain) {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            MockURLProtocol.install { request in
                Self.response(request, status, #"{"data":null,"error":"x"}"#)
            }
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let auth = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())
            let store = AuthStore(auth: auth, keychain: keychain, defaults: defaults)
            store.setPhaseForTesting(.authenticated(User(id: "owner-a", email: nil, username: nil, displayName: nil, createdAt: nil)))
            return (store, keychain)
        }

        @MainActor
        @Test("5: a marker older than 24 hours is gone, and a later 401 deletes nothing")
        func expiredMarkerIsNoDeletion() async throws {
            let defaults = Self.freshDefaults()
            let (store, keychain) = try storeWithSession(defaults: defaults, status: 401)
            let cleanups = Counter()
            store.localCleanupHook = { cleanups.bump() }
            store.markPendingWebDeletion()
            defaults.set(Date().addingTimeInterval(-25 * 60 * 60).timeIntervalSince1970, forKey: "auth.pendingWebDeletion.armedAt")

            #expect(!store.hasPendingWebDeletion)
            await store.reconcilePendingWebDeletion()

            #expect(cleanups.hits == 0, "no account-deleted cascade")
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-a")
            #expect(!defaults.bool(forKey: "auth.pendingWebDeletion"))
        }

        @MainActor
        @Test("5: inside the 24 hours a 401 still completes the web deletion")
        func freshMarkerStillDeletes() async throws {
            let defaults = Self.freshDefaults()
            let (store, keychain) = try storeWithSession(defaults: defaults, status: 401)
            let cleanups = Counter()
            store.localCleanupHook = { cleanups.bump() }
            store.markPendingWebDeletion()

            #expect(store.hasPendingWebDeletion)
            await store.reconcilePendingWebDeletion()

            #expect(cleanups.hits == 1)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
        }

        @MainActor
        @Test("5: a 404 from /api/auth/me is no verdict on the account")
        func notFoundIsInconclusive() async throws {
            let defaults = Self.freshDefaults()
            let (store, keychain) = try storeWithSession(defaults: defaults, status: 404)
            let cleanups = Counter()
            store.localCleanupHook = { cleanups.bump() }
            store.markPendingWebDeletion()

            await store.reconcilePendingWebDeletion()

            #expect(cleanups.hits == 0)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-a")
            #expect(store.hasPendingWebDeletion, "stays armed for the next foreground")
        }

        // MARK: - 6. 403 auth.mfa.enrollment_required, in the app's words

        static let mfaRefusal = #"""
        {"data":null,"error":"This account needs two-factor sign-in. Set it up in the web app under Settings > Security, then sign in here again.","meta":{"errorCode":"auth.mfa.enrollment_required"}}
        """#

        @MainActor
        @Test("6: the password door shows the catalog sentence, not the server's English")
        func passwordDoorShowsCatalogSentence() async {
            let keychain = InMemoryKeychain()
            MockURLProtocol.install { request in Self.response(request, 403, Self.mfaRefusal) }
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let store = AuthStore(
                auth: AuthService(api: api, keychain: keychain, passkey: NoopPasskey()),
                keychain: keychain,
                defaults: Self.freshDefaults()
            )

            await store.login(email: "admin@example.com", password: "correct horse")

            #expect(store.lastError?.signInFacingDescription == String(localized: "auth.mfaEnrollmentRequired.signIn"))
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
        }

        @MainActor
        @Test("6: the web hand-off shows the same sentence and keeps the password form closed")
        func webHandoffShowsSameSentence() async throws {
            let keychain = InMemoryKeychain()
            MockURLProtocol.install { request in Self.response(request, 403, Self.mfaRefusal) }
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let store = AuthStore(
                auth: AuthService(api: api, keychain: keychain, passkey: NoopPasskey()),
                keychain: keychain,
                defaults: Self.freshDefaults()
            )
            let callback = try #require(URL(string: "healthlog://login-callback?code=hlh_mfa000000000000000000000000000000000000000"))

            await store.handleWebLoginCallback(callback, codeVerifier: "verifier-0123456789012345678901234567890123")

            #expect(store.lastError?.signInFacingDescription == String(localized: "auth.mfaEnrollmentRequired.signIn"))
            #expect(!store.passwordFallbackRevealed, "the password form would meet the same refusal")
        }

        // MARK: - 7. The end of the refresh family becomes visible

        static func refreshBody(expiresAt: String) -> String {
            #"{"data":{"token":"access-\#(UUID().uuidString)","tokenExpiresAt":"2026-12-01T00:00:00.000Z","refreshToken":"refresh-\#(UUID().uuidString)","refreshTokenExpiresAt":"\#(expiresAt)"}}"#
        }

        @Test("7: a rotation that hands back the same refresh expiry marks the family's end")
        func stalledRefreshExpiryIsRecorded() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("device-a", forKey: KeychainKey.deviceID)
            let familyEnd = "2027-05-20T10:00:00.000Z"
            MockURLProtocol.install { request in Self.response(request, 200, Self.refreshBody(expiresAt: familyEnd)) }
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let auth = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())

            #expect(await auth.refresh() == .refreshed)
            #expect(keychain.getString(forKey: "auth.refreshTokenExpiryStalled") == nil, "first sight of the value")
            #expect(await auth.refresh() == .refreshed)
            let stored = keychain.getString(forKey: KeychainKey.refreshTokenExpiresAt)
            #expect(stored != nil)
            #expect(keychain.getString(forKey: "auth.refreshTokenExpiryStalled") == stored)
        }

        // MARK: - 8. A credential body does not follow a redirect off the host

        private func followed(from original: URL, to proposed: URL) async -> URLRequest? {
            var originalRequest = URLRequest(url: original)
            originalRequest.httpMethod = "POST"
            originalRequest.httpBody = Data(#"{"refreshToken":"secret"}"#.utf8)
            originalRequest.setValue("Bearer bearer-a", forHTTPHeaderField: "Authorization")
            var proposedRequest = originalRequest
            proposedRequest.url = proposed
            let session = URLSession(configuration: .ephemeral)
            defer { session.invalidateAndCancel() }
            let task = session.dataTask(with: originalRequest)
            let delegate = PinningDelegate(pinner: CertificatePinner())
            let redirect = HTTPURLResponse(
                url: original,
                statusCode: 308,
                httpVersion: nil,
                headerFields: ["Location": proposed.absoluteString]
            )!
            return await withCheckedContinuation { continuation in
                delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirect, newRequest: proposedRequest) {
                    continuation.resume(returning: $0)
                }
            }
        }

        @Test("8: 308 from host A to host B on /api/auth/refresh is not followed")
        func credentialRedirectIsRefused() async {
            let result = await followed(
                from: Self.serverA.appendingPathComponent("/api/auth/refresh"),
                to: Self.serverB.appendingPathComponent("/api/auth/refresh")
            )
            #expect(result == nil)
        }

        @Test("8: an ordinary request still follows, without its bearer; same host keeps everything")
        func ordinaryRedirectsStillFollow() async {
            let crossHost = await followed(
                from: Self.serverA.appendingPathComponent("/api/settings"),
                to: Self.serverB.appendingPathComponent("/api/settings")
            )
            #expect(crossHost != nil)
            #expect(crossHost?.value(forHTTPHeaderField: "Authorization") == nil)
            let sameHost = await followed(
                from: Self.serverA.appendingPathComponent("/api/auth/refresh"),
                to: Self.serverA.appendingPathComponent("/api/v2/auth/refresh")
            )
            #expect(sameHost?.value(forHTTPHeaderField: "Authorization") == "Bearer bearer-a")
        }

        // MARK: - 9. A sealed Keychain is no answer

        @MainActor
        @Test("9: bootstrap before the first unlock stays undecided, then takes the session over")
        func sealedKeychainLeavesPhaseUnknown() async throws {
            let keychain = SealedKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            keychain.isSealed = true
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let store = AuthStore(
                auth: AuthService(api: api, keychain: keychain, passkey: NoopPasskey()),
                keychain: keychain,
                defaults: Self.freshDefaults()
            )

            await store.bootstrap()
            #expect(store.phase == .unknown)

            keychain.isSealed = false
            await store.bootstrap()
            #expect(store.phase.isAuthenticatedForTesting)
        }
    }

    // MARK: - Helpers

    extension AuthStore.Phase {
        var isAuthenticatedForTesting: Bool {
            if case .authenticated = self { return true }
            return false
        }
    }

    /// Records `Authorization` values in order.
    final class HeaderLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String?] = []
        func record(_ value: String?) {
            lock.withLock { storage.append(value) }
        }

        var values: [String?] {
            lock.withLock { storage }
        }
    }

    /// A Keychain that can be sealed like one before the first unlock:
    /// `getString` finds nothing and `readData` says `.unavailable`.
    final class SealedKeychain: KeychainStoring, @unchecked Sendable {
        private let inner = InMemoryKeychain()
        private let lock = NSLock()
        private var sealed = false

        var isSealed: Bool {
            get { lock.withLock { sealed } }
            set { lock.withLock { sealed = newValue } }
        }

        func setString(_ value: String, forKey key: String) throws {
            try inner.setString(value, forKey: key)
        }

        func getString(forKey key: String) -> String? {
            isSealed ? nil : inner.getString(forKey: key)
        }

        func setData(_ data: Data, forKey key: String) throws {
            try inner.setData(data, forKey: key)
        }

        func getData(forKey key: String) -> Data? {
            isSealed ? nil : inner.getData(forKey: key)
        }

        func remove(forKey key: String) throws {
            try inner.remove(forKey: key)
        }

        func removeAll() throws {
            try inner.removeAll()
        }

        func readData(forKey key: String) -> KeychainRead {
            if isSealed { return .unavailable(errSecInteractionNotAllowed) }
            return inner.getData(forKey: key).map(KeychainRead.found) ?? .missing
        }
    }

    /// A URL protocol whose handler may decline to answer: `nil` leaves the
    /// request hanging until the session gives up on it.
    final class HangingURLProtocol: URLProtocol, @unchecked Sendable {
        typealias Handler = @Sendable (URLRequest) -> (Int, String)?
        private nonisolated(unsafe) static var _handler: Handler?
        private static let lock = NSLock()
        static var handler: Handler? {
            get { lock.withLock { _handler } }
            set { lock.withLock { _handler = newValue } }
        }

        override class func canInit(with _: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            guard let answer = Self.handler?(request) else { return }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.0, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(answer.1.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    /// A one-route HTTP/1.1 server on 127.0.0.1 that answers every request
    /// with `200 {"data":{}}` and a session `Set-Cookie`, and records the
    /// `Cookie` and `Authorization` headers it was sent.
    final class LoopbackHTTPServer: @unchecked Sendable {
        struct Seen {
            let cookie: String?
            let authorization: String?
        }

        private let listener: NWListener
        private let queue = DispatchQueue(label: "auth-bughunt.loopback")
        private let lock = NSLock()
        private var seen: [Seen] = []
        private(set) var port: UInt16 = 0

        private init(listener: NWListener) {
            self.listener = listener
        }

        static func start() async throws -> LoopbackHTTPServer {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let server = try LoopbackHTTPServer(listener: NWListener(using: parameters))
            server.listener.newConnectionHandler = { [weak server] connection in
                server?.serve(connection)
            }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = OnceFlag()
                server.listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if once.claim() { continuation.resume() }
                    case let .failed(error): if once.claim() { continuation.resume(throwing: error) }
                    default: break
                    }
                }
                server.listener.start(queue: server.queue)
            }
            server.port = server.listener.port?.rawValue ?? 0
            return server
        }

        var requests: [Seen] {
            lock.withLock { seen }
        }

        func stop() {
            listener.cancel()
        }

        private func serve(_ connection: NWConnection) {
            connection.start(queue: queue)
            receive(on: connection, buffer: Data())
        }

        private func receive(on connection: NWConnection, buffer: Data) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
                guard let self else { return }
                var buffer = buffer
                if let data { buffer.append(data) }
                guard let head = String(data: buffer, encoding: .utf8), head.contains("\r\n\r\n") else {
                    if isComplete || error != nil { connection.cancel() } else { receive(on: connection, buffer: buffer) }
                    return
                }
                record(head)
                let body = #"{"data":{}}"#
                let response = "HTTP/1.1 200 OK\r\n"
                    + "Content-Type: application/json\r\n"
                    + "Set-Cookie: hl_session=loopback-session; Path=/; HttpOnly\r\n"
                    + "Content-Length: \(body.utf8.count)\r\n"
                    + "Connection: close\r\n\r\n" + body
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        private func record(_ head: String) {
            var cookie: String?
            var authorization: String?
            for line in head.components(separatedBy: "\r\n") {
                let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                switch parts[0].lowercased() {
                case "cookie": cookie = parts[1]
                case "authorization": authorization = parts[1]
                default: break
                }
            }
            lock.withLock { seen.append(Seen(cookie: cookie, authorization: authorization)) }
        }
    }

    final class OnceFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.withLock {
                guard !claimed else { return false }
                claimed = true
                return true
            }
        }
    }

#endif
