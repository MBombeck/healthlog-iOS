// #1741 — the refresh runs under background time.
//
// The server rotates the refresh token on every `POST /api/auth/refresh`. When
// iOS suspends the app while that answer is on the wire, the app keeps the token
// the server has already spent, and the next refresh is a replay
// (`401 auth.refresh.reuse`) that signs the person out. The refresh therefore
// takes a background-execution lease before the send and gives it back once the
// rotated pair is in the Keychain, or the refresh has failed. An expiring lease
// must not turn a refresh into a sign-out, and a refused one sends nothing.
//
// Drives the REAL `AuthService.refresh()` over the REAL `APIClient`; only the
// transport and the lease are doubles.

// swiftlint:disable force_unwrapping

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing
    #if canImport(AuthenticationServices)
        import AuthenticationServices
    #endif

    @Suite("The refresh holds a background lease from send to Keychain write", .serialized, .mockURLSession)
    struct RefreshBackgroundLeaseTests {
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

        /// Records every lease taken and released. `expires` cancels the body's
        /// task right away, through the production `Expiry` bridge, the way the
        /// UIKit lease does when iOS reclaims the time mid-refresh.
        private final class RecordingLease: BackgroundExecutionLeasing, @unchecked Sendable {
            private let lock = NSLock()
            private let grants: Bool
            private let expires: Bool
            private let onRelease: @Sendable () -> String?
            private var _names: [String] = []
            private var _released = 0
            private var _refreshTokenAtRelease: String?

            init(grants: Bool = true, expires: Bool = false, onRelease: @escaping @Sendable () -> String? = { nil }) {
                self.grants = grants
                self.expires = expires
                self.onRelease = onRelease
            }

            var names: [String] {
                lock.withLock { _names }
            }

            var released: Int {
                lock.withLock { _released }
            }

            var isHeld: Bool {
                lock.withLock { _names.count > _released }
            }

            var refreshTokenAtRelease: String? {
                lock.withLock { _refreshTokenAtRelease }
            }

            func withLease<T: Sendable>(
                named name: String,
                _ body: @escaping @Sendable () async throws -> T
            ) async throws -> T? {
                lock.withLock { _names.append(name) }
                guard grants else {
                    lock.withLock { _released += 1 }
                    return nil
                }
                defer {
                    let stored = onRelease()
                    lock.withLock {
                        _released += 1
                        _refreshTokenAtRelease = stored
                    }
                }
                guard expires else { return try await body() }
                let expiry = UIKitBackgroundExecutionLease.Expiry()
                expiry.expire()
                let work = Task { try await body() }
                expiry.attach { work.cancel() }
                return try await work.value
            }
        }

        /// What the stub server saw, and whether the lease was held at that moment.
        private final class Wire: @unchecked Sendable {
            private let lock = NSLock()
            private var _heldAtSend: [Bool] = []
            func record(heldAtSend: Bool) {
                lock.withLock { _heldAtSend.append(heldAtSend) }
            }

            var heldAtSend: [Bool] {
                lock.withLock { _heldAtSend }
            }
        }

        enum Answer: String, CaseIterable, Sendable {
            case rotated
            case reuse
            case superseded
            case offline
        }

        private static let deviceID = "0b5c6f1e-device-bound"
        private static let oldRefresh = "hlr_refresh_OLD"
        private static let newRefresh = "hlr_refresh_NEW"

        private func makeService(_ keychain: KeychainStoring, lease: RecordingLease) -> AuthService {
            let env = AppEnvironment(
                baseURL: URL(string: "https://test.healthlog.local")!,
                bundleID: "dev.healthlog.app",
                appVersion: "0.1.0",
                buildNumber: "1"
            )
            let api = APIClient(environment: env, keychain: keychain, sessionConfiguration: .mock())
            return AuthService(api: api, keychain: keychain, passkey: NoopPasskey(), refreshLease: lease)
        }

        private func seededKeychain() throws -> InMemoryKeychain {
            let keychain = InMemoryKeychain()
            try keychain.setString(Self.deviceID, forKey: KeychainKey.deviceID)
            try keychain.setString("hlk_bearer_OLD", forKey: KeychainKey.authToken)
            try keychain.setString(Self.oldRefresh, forKey: KeychainKey.refreshToken)
            try keychain.setString("usr_1", forKey: KeychainKey.userID)
            return keychain
        }

        private static func reply(_ req: URLRequest, _ status: Int, _ body: String) -> (HTTPURLResponse, Data?) {
            (HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
        }

        private func installServer(_ answer: Answer, wire: Wire, lease: RecordingLease) {
            MockURLProtocol.install { req in
                wire.record(heldAtSend: lease.isHeld)
                switch answer {
                case .rotated:
                    return Self.reply(req, 200, #"""
                    {"data":{"token":"hlk_bearer_NEW","tokenExpiresAt":"2030-01-01T00:00:00.000Z","refreshToken":"hlr_refresh_NEW","refreshTokenExpiresAt":"2030-02-01T00:00:00.000Z"},"error":null}
                    """#)
                case .reuse:
                    return Self.reply(req, 401, #"{"data":null,"error":"reuse","meta":{"errorCode":"auth.refresh.reuse"}}"#)
                case .superseded:
                    return Self.reply(
                        req,
                        409,
                        #"{"data":null,"error":"Refresh superseded","meta":{"errorCode":"auth.refresh.superseded"}}"#
                    )
                case .offline:
                    throw URLError(.notConnectedToInternet)
                }
            }
        }

        private static func expected(_ answer: Answer) -> (outcome: RefreshOutcome, storedRefresh: String) {
            switch answer {
            case .rotated: (.refreshed, newRefresh)
            case .reuse: (.authFailure, oldRefresh)
            case .superseded, .offline: (.transient, oldRefresh)
            }
        }

        @Test("every exit takes one lease before the send and releases it after the Keychain write", arguments: Answer.allCases)
        func leaseCoversEveryExit(_ answer: Answer) async throws {
            let keychain = try seededKeychain()
            let lease = RecordingLease { keychain.getString(forKey: KeychainKey.refreshToken) }
            let wire = Wire()
            installServer(answer, wire: wire, lease: lease)

            let outcome = await makeService(keychain, lease: lease).refresh()

            let expected = Self.expected(answer)
            #expect(outcome == expected.outcome)
            #expect(lease.names == [AuthService.refreshLeaseName], "exactly one lease per refresh")
            #expect(lease.released == 1, "the lease is given back on every exit")
            #expect(wire.heldAtSend == [true], "the lease is taken before the request goes out")
            #expect(lease.refreshTokenAtRelease == expected.storedRefresh, "released only after the Keychain write")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == expected.storedRefresh)
        }

        @Test("an expiring lease cancels nothing: the rotated pair still lands, nobody is signed out")
        func expiryKeepsTheRotatedPair() async throws {
            let keychain = try seededKeychain()
            let lease = RecordingLease(expires: true) { keychain.getString(forKey: KeychainKey.refreshToken) }
            let wire = Wire()
            installServer(.rotated, wire: wire, lease: lease)

            let outcome = await makeService(keychain, lease: lease).refresh()

            // A cancelled send would drop the answer the server has already
            // committed to; the spent token would then make the next refresh a
            // replay. The refresh must outlive the lease's cancellation.
            #expect(outcome == .refreshed)
            #expect(wire.heldAtSend.count == 1)
            #expect(lease.released == 1)
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == Self.newRefresh)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "hlk_bearer_NEW")
        }

        @Test("a refused lease sends nothing and keeps the session")
        func refusedLeaseSendsNothing() async throws {
            let keychain = try seededKeychain()
            let lease = RecordingLease(grants: false)
            let wire = Wire()
            installServer(.rotated, wire: wire, lease: lease)

            let outcome = await makeService(keychain, lease: lease).refresh()

            #expect(outcome == .transient, "never a sign-out")
            #expect(wire.heldAtSend.isEmpty, "a single-use token is not spent without time to store its successor")
            #expect(lease.names == [AuthService.refreshLeaseName])
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == Self.oldRefresh)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "hlk_bearer_OLD")
        }
    }

#endif
