// The bearer goes only to the server that issued it.
//
// The sign-in screen's address step changed the server and left the tokens in
// place. `APIClient` attached whatever bearer the Keychain held to every
// request for whatever base URL was configured, so the first cold launch after
// such a change sent server A's bearer to server B. `CredentialHostBinding`
// stores the issuing origin with the tokens and `buildURLRequest` refuses
// every other origin.
//
// Drives the REAL `APIClient` (and, for login and refresh, the REAL
// `AuthService`) over `MockURLProtocol`. The update path, an installation from
// before the binding, is the first case, because it is the one every existing
// user takes.

// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing
    #if canImport(AuthenticationServices)
        import AuthenticationServices
    #endif

    @Suite("Credential host binding", .serialized, .mockURLSession)
    struct CredentialHostBindingTests {
        private final class NoopPasskey: PasskeyServiceProtocol, @unchecked Sendable {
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

        /// One request as the stub server saw it.
        private struct Seen {
            let host: String
            let path: String
            let authorization: String?
        }

        /// What the stub server saw, in order.
        private final class Wire: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [Seen] = []

            func record(_ request: URLRequest) {
                lock.lock()
                defer { lock.unlock() }
                storage.append(Seen(
                    host: request.url?.host ?? "",
                    path: request.url?.path ?? "",
                    authorization: request.value(forHTTPHeaderField: "Authorization")
                ))
            }

            var requests: [Seen] {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }

        private final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }

            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }

            var isZero: Bool {
                count < 1
            }
        }

        private static let serverA = URL(string: "https://a.healthlog.local")!
        private static let serverB = URL(string: "https://b.healthlog.local")!
        private static let serverAMixedCase = URL(string: "https://A.HealthLog.local/")!
        private static let serverAOtherPort = URL(string: "https://a.healthlog.local:8443")!

        private static func environment(_ url: URL) -> AppEnvironment {
            AppEnvironment(baseURL: url, bundleID: "dev.healthlog.app", appVersion: "0.1.0", buildNumber: "1")
        }

        private static func seedSession(_ keychain: KeychainStoring, boundTo url: URL?) throws {
            try keychain.setString("bearer-of-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-of-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            if let fingerprint = CredentialHostBinding.fingerprint(of: url) {
                try keychain.setString(fingerprint, forKey: KeychainKey.credentialHostFingerprint)
            }
        }

        private static func installServer(_ wire: Wire, status: Int = 200, body: String = #"{"data":{}}"#) {
            MockURLProtocol.install { request in
                wire.record(request)
                return (
                    HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                    Data(body.utf8)
                )
            }
        }

        private static let loginBodyB = """
        {"data":{"user":{"id":"owner-b","email":"b@example.com","username":"b","displayName":"B"},\
        "token":"bearer-of-b","tokenExpiresAt":"2030-01-01T00:00:00Z",\
        "refreshToken":"refresh-of-b","refreshTokenExpiresAt":"2030-02-01T00:00:00Z"}}
        """

        private static let probe = APIRequest<EmptyPayload>(method: .get, path: "/api/settings", maxRetries: 0)

        // MARK: - Update path

        @Test("Update: bestehende Sitzung ohne gespeicherten Host bleibt angemeldet und übernimmt den Host")
        func legacySessionAdoptsCurrentHost() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: nil)
            let wire = Wire()
            Self.installServer(wire)
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())

            try await api.sendVoid(Self.probe)

            #expect(wire.requests.map(\.authorization) == ["Bearer bearer-of-a"])
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-a")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == "refresh-of-a")
            #expect(
                keychain.getString(forKey: KeychainKey.credentialHostFingerprint)
                    == CredentialHostBinding.fingerprint(of: Self.serverA)
            )
        }

        @Test("Update: nach der Übernahme geht der Bearer nicht an einen anderen Host")
        func adoptedHostThenRefusesAnother() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: nil)
            let wire = Wire()
            Self.installServer(wire)
            try await APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
                .sendVoid(Self.probe)

            try await APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())
                .sendVoid(Self.probe)

            #expect(wire.requests.map(\.authorization) == ["Bearer bearer-of-a", nil])
        }

        @Test("Ein Token ohne Nutzer-ID bindet keinen Host")
        func orphanTokenBindsNoHost() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-of-a", forKey: KeychainKey.authToken)
            let wire = Wire()
            Self.installServer(wire)
            let api = APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())

            try await api.sendVoid(Self.probe)

            // Not a resumable session: `bootstrap()` discards it at launch
            // (`AuthStoreBootstrapTests`). Until then it adopts no origin, so a
            // later complete session binds the server that issued it.
            #expect(keychain.getString(forKey: KeychainKey.credentialHostFingerprint) == nil)
        }

        // MARK: - Foreign host

        @Test("Kein Bearer an einen fremden Host: ohne Bearer senden, Token verwerfen, Sitzung beenden")
        func noBearerToForeignHost() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverA)
            let wire = Wire()
            Self.installServer(wire)
            let ended = Counter()
            let api = APIClient(
                environment: Self.environment(Self.serverB),
                keychain: keychain,
                sessionConfiguration: .mock(),
                onUnauthorized: { ended.increment() }
            )

            try await api.sendVoid(Self.probe)

            #expect(wire.requests.count == 1)
            #expect(wire.requests.first?.host == "b.healthlog.local")
            #expect(wire.requests.first?.authorization == nil)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == nil)
            #expect(keychain.getString(forKey: KeychainKey.credentialHostFingerprint) == nil)
            for _ in 0 ..< 200 where ended.isZero {
                await Task.yield()
            }
            #expect(ended.count == 1, "the session that believed in the token is ended once")
        }

        @Test("Auch ein mitgegebener Lease-Bearer geht nicht an einen fremden Host")
        func pinnedLeaseBearerIsStripped() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverA)
            let wire = Wire()
            Self.installServer(wire)
            let api = APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())

            try await api.sendVoid(APIRequest<EmptyPayload>(
                method: .get,
                path: "/api/settings",
                extraHeaders: ["Authorization": "Bearer bearer-of-a"],
                maxRetries: 0
            ))

            #expect(wire.requests.map(\.authorization) == [nil])
        }

        @Test("Der eigene Host bekommt den Bearer, Port und Schreibweise zählen zum Ursprung")
        func sameOriginKeepsBearer() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverAMixedCase)
            let wire = Wire()
            Self.installServer(wire)
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())

            try await api.sendVoid(Self.probe)

            #expect(wire.requests.map(\.authorization) == ["Bearer bearer-of-a"])
            #expect(
                CredentialHostBinding.origin(of: Self.serverAOtherPort)
                    != CredentialHostBinding.origin(of: Self.serverA)
            )
        }

        // MARK: - Refresh

        @Test("Refresh gegen einen fremden Host: nichts wird gesendet, das Ergebnis ist ein Auth-Fehler")
        func refreshNeverLeavesForForeignHost() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverA)
            let wire = Wire()
            Self.installServer(wire)
            let api = APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())
            let service = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())

            let outcome = await service.refresh()

            #expect(outcome == .authFailure)
            #expect(wire.requests.isEmpty, "the refresh token never reached the foreign host")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == nil)
        }

        @Test("Refresh gegen den eigenen Host speichert den Host mit dem neuen Token")
        func refreshKeepsBinding() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverA)
            let wire = Wire()
            Self.installServer(wire, body: #"""
            {"data":{"token":"bearer-of-a-2","tokenExpiresAt":"2030-01-01T00:00:00Z","refreshToken":"refresh-of-a-2","refreshTokenExpiresAt":"2030-02-01T00:00:00Z"},"error":null}
            """#)
            let api = APIClient(environment: Self.environment(Self.serverA), keychain: keychain, sessionConfiguration: .mock())
            let service = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())

            #expect(await service.refresh() == .refreshed)

            #expect(wire.requests.map(\.path) == ["/api/auth/refresh"])
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-a-2")
            #expect(
                keychain.getString(forKey: KeychainKey.credentialHostFingerprint)
                    == CredentialHostBinding.fingerprint(of: Self.serverA)
            )
        }

        // MARK: - Login

        @Test("Login speichert den ausstellenden Host mit den Tokens")
        func loginBindsIssuer() async throws {
            let keychain = InMemoryKeychain()
            let wire = Wire()
            Self.installServer(wire, body: Self.loginBodyB)
            let api = APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())
            let service = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())

            _ = try await service.login(email: "b@example.com", password: "pw")

            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-b")
            #expect(
                keychain.getString(forKey: KeychainKey.credentialHostFingerprint)
                    == CredentialHostBinding.fingerprint(of: Self.serverB)
            )
        }

        @Test("Login am neuen Host verwirft die alten Tokens, ohne sie zu senden")
        func loginOnNewHostDropsOldTokens() async throws {
            let keychain = InMemoryKeychain()
            try Self.seedSession(keychain, boundTo: Self.serverA)
            let wire = Wire()
            Self.installServer(wire, body: Self.loginBodyB)
            let api = APIClient(environment: Self.environment(Self.serverB), keychain: keychain, sessionConfiguration: .mock())
            let service = AuthService(api: api, keychain: keychain, passkey: NoopPasskey())

            _ = try await service.login(email: "b@example.com", password: "pw")

            #expect(wire.requests.map(\.authorization) == [nil])
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-b")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == "refresh-of-b")
            #expect(
                keychain.getString(forKey: KeychainKey.credentialHostFingerprint)
                    == CredentialHostBinding.fingerprint(of: Self.serverB)
            )
        }
    }

#endif
