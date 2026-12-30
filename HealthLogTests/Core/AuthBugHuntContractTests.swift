// BUGHUNT-2-AUTH (Stufe G): the contracts of the new surfaces.
//
// `AuthBugHuntTests` holds the failing-first test of each finding; this suite
// pins the shapes the fixes introduced: the server 1.50 enrolment field and its
// 1.49 fallback, the typed sign-in refusal, the grace and session-end notices,
// the intent cache, the token pair of a password change and the cookie policy.

// swiftlint:disable force_unwrapping file_length type_body_length

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing
    #if canImport(UserNotifications)
        import UserNotifications
    #endif

    @Suite("BUGHUNT-2-AUTH: contracts", .serialized, .mockURLSession)
    struct AuthBugHuntContractTests {
        typealias Base = AuthBugHuntTests

        static let mePath = "/api/auth/me"

        static func meResponse(
            _ request: URLRequest,
            body: String = #"{"data":{}}"#,
            setCookie: String? = nil
        ) -> (HTTPURLResponse, Data?) {
            let headers = setCookie.map { ["Set-Cookie": $0] }
            return (
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!,
                Data(body.utf8)
            )
        }

        static func client(_ keychain: KeychainStoring = InMemoryKeychain(), base: URL = Base.serverA) -> APIClient {
            APIClient(environment: Base.environment(base), keychain: keychain, sessionConfiguration: .mock())
        }

        // MARK: - 1. Cookie policy

        @Test("1: every session configuration the client builds refuses cookies")
        func disableCookiesSetsAllThree() {
            let config = URLSessionConfiguration.default
            APIClient.disableCookies(config)
            #expect(config.httpCookieStorage == nil)
            #expect(config.httpShouldSetCookies == false)
            #expect(config.httpCookieAcceptPolicy == .never)
        }

        @Test("1: the purge empties the jar an earlier build filled (update path)")
        func purgeEmptiesTheJar() throws {
            let jar = HTTPCookieStorage.sharedCookieStorage(forGroupContainerIdentifier: "auth-bughunt.\(UUID().uuidString)")
            let cookie = try #require(HTTPCookie(properties: [
                .name: "hl_session", .value: "left-over", .domain: "a.healthlog.local", .path: "/"
            ]))
            jar.setCookie(cookie)
            #expect(jar.cookies?.isEmpty == false)
            APIClient.purgeStoredCookies(in: jar)
            #expect(jar.cookies?.isEmpty ?? true)
        }

        // MARK: - 1 + 6. The enrolment state from /api/auth/me

        @Test("6: server 1.50 bodies decode into the three states")
        func enrollmentBodiesDecode() throws {
            func status(_ json: String) -> MfaEnrollmentStatus? {
                MfaEnrollmentRepository.projection(from: Data(json.utf8))?.status
            }
            let grace = status(#"{"data":{"mfaEnrollment":{"state":"grace","dueAt":"2026-12-09T10:00:00.000Z"}}}"#)
            let dueAt = try #require(grace?.graceDueAt)
            #expect(dueAt == ISO8601DateFormatter().date(from: "2026-12-09T10:00:00Z"))
            #expect(status(#"{"data":{"mfaEnrollment":{"state":"required","dueAt":"2026-11-20T10:00:00.000Z"}}}"#) == .required)
            #expect(status(#"{"data":{"mfaEnrollment":{"state":"none","dueAt":null}}}"#) == MfaEnrollmentStatus.none)
            #expect(status(#"{"data":{}}"#) == nil, "1.49: the body says nothing")
            #expect(status(#"{"data":{"mfaEnrollment":{"state":"later"}}}"#) == nil, "an unknown state is no answer")
            #expect(status(#"{"data":{"mfaEnrollment":true}}"#) == nil, "a wrong shape falls back, not fails")
        }

        @Test("1+6: server 1.49 still gates through the Set-Cookie header of /me, with no cookie jar")
        func legacyHintHeaderStillGates() async throws {
            MockURLProtocol.install { request in
                Self.meResponse(request, setCookie: "hl_mfa_enroll=required; Path=/; Max-Age=2592000; Secure; SameSite=Strict")
            }
            let repo = MfaEnrollmentRepository(api: Self.client())
            #expect(try await repo.fetchEnrollment() == .required)
            #expect(try await repo.fetchEnrollmentRequired())
        }

        @Test("1+6: a cleared hint header or none at all reads as not required")
        func clearedHintHeaderLiftsTheGate() async throws {
            MockURLProtocol.install { request in
                Self.meResponse(request, setCookie: "hl_mfa_enroll=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT")
            }
            #expect(try await MfaEnrollmentRepository(api: Self.client()).fetchEnrollment() == MfaEnrollmentStatus.none)
            MockURLProtocol.install { request in Self.meResponse(request) }
            #expect(try await MfaEnrollmentRepository(api: Self.client()).fetchEnrollment() == MfaEnrollmentStatus.none)
        }

        @Test("6: the 1.50 field wins over the hint header")
        func bodyFieldWinsOverHeader() async throws {
            MockURLProtocol.install { request in
                Self.meResponse(
                    request,
                    body: #"{"data":{"mfaEnrollment":{"state":"grace","dueAt":"2026-12-09T10:00:00.000Z"}}}"#,
                    setCookie: "hl_mfa_enroll=required; Path=/"
                )
            }
            let status = try await MfaEnrollmentRepository(api: Self.client()).fetchEnrollment()
            #expect(status.graceDueAt != nil)
            #expect(!status.isRequired)
        }

        @MainActor
        @Test("6: the gate store keeps the grace deadline and leaves the gate down")
        func gateStoreCarriesGrace() async throws {
            MockURLProtocol.install { request in
                Self.meResponse(request, body: #"{"data":{"mfaEnrollment":{"state":"grace","dueAt":"2099-12-09T10:00:00.000Z"}}}"#)
            }
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: Self.client()))
            await store.refresh()
            #expect(store.hasLoaded)
            #expect(!store.isRequired)
            let dueAt = try #require(store.graceDueAt)
            #expect(!MfaEnrollmentGateStore.shouldGate(hasLoaded: store.hasLoaded, isEnforcedByServer: store.isEnforcedByServer))
            #expect(MfaEnrollmentGateStore.showsGraceNotice(graceDueAt: dueAt, isRequired: false, dismissedDueAt: ""))
            store.clearOnLogout()
            #expect(store.graceDueAt == nil)
        }

        @Test("6: the grace notice hides per deadline, after it and under the gate")
        func graceNoticeRule() {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let dueAt = now.addingTimeInterval(5 * 86400)
            let token = MfaEnrollmentGateStore.graceDismissalToken(dueAt)
            #expect(MfaEnrollmentGateStore.showsGraceNotice(graceDueAt: dueAt, isRequired: false, dismissedDueAt: "", now: now))
            #expect(!MfaEnrollmentGateStore.showsGraceNotice(graceDueAt: dueAt, isRequired: false, dismissedDueAt: token, now: now))
            #expect(MfaEnrollmentGateStore.showsGraceNotice(
                graceDueAt: dueAt.addingTimeInterval(86400), isRequired: false, dismissedDueAt: token, now: now
            ), "a new deadline asks again")
            #expect(!MfaEnrollmentGateStore.showsGraceNotice(
                graceDueAt: now.addingTimeInterval(-1),
                isRequired: false,
                dismissedDueAt: "",
                now: now
            ))
            #expect(!MfaEnrollmentGateStore.showsGraceNotice(graceDueAt: dueAt, isRequired: true, dismissedDueAt: "", now: now))
            #expect(!MfaEnrollmentGateStore.showsGraceNotice(graceDueAt: nil, isRequired: false, dismissedDueAt: "", now: now))
        }

        // MARK: - 6. The typed refusal

        @Test("6: the code is typed once, never signs out, and has the catalog sentence")
        func refusalIsTyped() {
            let meta = APIEnvelopeMeta(errorCode: "auth.mfa.enrollment_required")
            #expect(throws: HLError.mfaEnrollmentRequired) { try APIRefusal.throwIfReasoned(meta) }
            #expect(RefreshOutcome.classify(HLError.mfaEnrollmentRequired) == .transient)
            let sentence = String(localized: "auth.mfaEnrollmentRequired.signIn")
            #expect(HLError.mfaEnrollmentRequired.signInFacingDescription == sentence)
            #expect(HLError.mfaEnrollmentRequired.userFacingDescription == sentence)
        }

        @MainActor
        @Test("6: the SSO token exchange shows the same refusal")
        func ssoDoorShowsTheRefusal() async throws {
            let keychain = InMemoryKeychain()
            MockURLProtocol.install { request in Base.response(request, 403, Base.mfaRefusal) }
            let store = AuthStore(
                auth: AuthService(api: Self.client(keychain), keychain: keychain, passkey: Base.NoopPasskey()),
                keychain: keychain,
                defaults: Base.freshDefaults()
            )
            let callback = try #require(URL(string: "healthlog://oidc-callback?code=hlo_mfa0000000000000000000000000000000000000000"))
            await store.handleSSOCallback(callback, codeVerifier: "verifier-0123456789012345678901234567890123")
            #expect(store.lastError == .mfaEnrollmentRequired)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == nil)
        }

        // MARK: - 7. Session end: the notice card and the notification

        @Test("7: the card shows in the last fourteen days of a stalled expiry only (#307)")
        func sessionEndingSoonRule() throws {
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            let formatter = ISO8601DateFormatter()
            func probe(daysAhead: Double, stalled: Bool) throws -> Date? {
                let keychain = InMemoryKeychain()
                let stored = formatter.string(from: now.addingTimeInterval(daysAhead * 86400))
                try keychain.setString(stored, forKey: KeychainKey.refreshTokenExpiresAt)
                if stalled { try keychain.setString(stored, forKey: KeychainKey.refreshTokenExpiryStalled) }
                return AuthService.sessionEndingSoon(keychain: keychain, now: now)
            }
            #expect(try probe(daysAhead: 6, stalled: true) != nil)
            #expect(try probe(daysAhead: 13.9, stalled: true) != nil)
            #expect(try probe(daysAhead: 14.1, stalled: true) == nil, "too far ahead")
            #expect(try probe(daysAhead: 6, stalled: false) == nil, "a growing expiry is no end")
            #expect(try probe(daysAhead: -1, stalled: true) == nil, "already over")
            let keychain = InMemoryKeychain()
            try keychain.setString(formatter.string(from: now.addingTimeInterval(6 * 86400)), forKey: KeychainKey.refreshTokenExpiresAt)
            try keychain.setString(formatter.string(from: now.addingTimeInterval(5 * 86400)), forKey: KeychainKey.refreshTokenExpiryStalled)
            #expect(AuthService.sessionEndingSoon(keychain: keychain, now: now) == nil, "the marker belongs to another value")
        }

        @MainActor
        @Test("7: the notice is an ask row with a later, and later holds for its day only")
        func sessionEndingAsk() {
            let end = Date(timeIntervalSince1970: 1_800_000_000)
            let ask = SessionEndingNoticeCard.ask(endsAt: end)
            #expect(ask.actions.count == 2)
            #expect(TodayAskRoute.laterAction(of: ask)?.labelKey == "daily.action.later")
            #expect(!SessionEndingNoticeCard.isPutOff(at: 0, now: end))
            let tapped = end.timeIntervalSinceReferenceDate
            #expect(SessionEndingNoticeCard.isPutOff(at: tapped, now: end))
            #expect(!SessionEndingNoticeCard.isPutOff(at: tapped, now: end.addingTimeInterval(86400)))
        }

        @Test("7: a growing expiry clears the marker, and the marker goes with the session")
        func growingExpiryClearsTheMarker() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-a", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            try keychain.setString("device-a", forKey: KeychainKey.deviceID)
            let expiries = ExpirySequence(["2027-05-20T10:00:00.000Z", "2027-05-20T10:00:00.000Z", "2027-05-21T10:00:00.000Z"])
            MockURLProtocol.install { request in Base.response(request, 200, Base.refreshBody(expiresAt: expiries.next())) }
            let auth = AuthService(api: Self.client(keychain), keychain: keychain, passkey: Base.NoopPasskey())
            _ = await auth.refresh()
            _ = await auth.refresh()
            #expect(keychain.getString(forKey: KeychainKey.refreshTokenExpiryStalled) != nil)
            _ = await auth.refresh()
            #expect(keychain.getString(forKey: KeychainKey.refreshTokenExpiryStalled) == nil)

            _ = await auth.refresh()
            try keychain.setString("2027-05-21T10:00:00Z", forKey: KeychainKey.refreshTokenExpiryStalled)
            _ = try await auth.invalidateAndWipeSessionCredentials()
            #expect(keychain.getString(forKey: KeychainKey.refreshTokenExpiryStalled) == nil)
            #expect(CredentialHostBinding.credentialKeys.contains(KeychainKey.refreshTokenExpiryStalled))
        }

        #if canImport(UserNotifications)
            @Test("7: the notice says only that the session ended, at once, once")
            func sessionEndedNoticeContent() {
                let request = SessionEndedNotice.request()
                #expect(request.identifier == SessionEndedNotice.requestIdentifier)
                #expect(request.trigger == nil)
                #expect(request.content.categoryIdentifier == SessionEndedNotice.categoryIdentifier)
                #expect(request.content.title == String(localized: "session.ended.notification.title"))
                #expect(request.content.body == String(localized: "session.ended.notification.body"))
                #expect(request.content.userInfo.isEmpty, "no account, no medication, no value")
            }
        #endif

        @Test("7: only a session the server ended announces itself")
        func onlyTokenExpiryAnnounces() {
            #expect(LogoutReason.tokenExpired.announcesSessionEnd)
            #expect(!LogoutReason.userInitiated.announcesSessionEnd)
            #expect(!LogoutReason.accountDeleted.announcesSessionEnd)
            #expect(!LogoutReason.switchServer.announcesSessionEnd)
        }

        @MainActor
        @Test("1+7: the 401 bridge clears reminders, then posts exactly one notice, and empties the cookie jar")
        func bridgePostsOneNoticeAfterClearing() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-a", forKey: KeychainKey.authToken)
            try keychain.setString("account-a", forKey: KeychainKey.userID)
            let container = makeContainer(keychain: keychain)
            container.authStore.setPhaseForTesting(.authenticated(
                User(id: "account-a", email: nil, username: nil, displayName: nil, createdAt: .now)
            ))
            let order = EventLog()
            container.notificationClearOnLogoutHook = { @MainActor in order.record("clear") }
            container.sessionEndedNoticeHook = { @MainActor in order.record("notice") }
            let leftOver = try #require(HTTPCookie(properties: [
                .name: "hl_session", .value: "left-over", .domain: "bughunt-bridge.healthlog.local", .path: "/"
            ]))
            HTTPCookieStorage.shared.setCookie(leftOver)

            await container.unauthorizedRef.invoke()

            #expect(order.events == ["clear", "notice"])
            #expect(container.authStore.phase == .unauthenticated)
            let remaining = try HTTPCookieStorage.shared.cookies(for: #require(URL(string: "https://bughunt-bridge.healthlog.local"))) ?? []
            #expect(remaining.isEmpty)

            let tapped = EventLog()
            let signOutKeychain = InMemoryKeychain()
            try signOutKeychain.setString("bearer-a", forKey: KeychainKey.authToken)
            let signOutContainer = makeContainer(keychain: signOutKeychain)
            signOutContainer.notificationClearOnLogoutHook = { @MainActor in tapped.record("clear") }
            signOutContainer.sessionEndedNoticeHook = { @MainActor in tapped.record("notice") }
            let postLogout = try #require(signOutContainer.authStore.onPostLogoutHook)
            await postLogout()
            #expect(tapped.events == ["clear"], "a person who signed out knows it")
        }

        @MainActor
        private func makeContainer(keychain: KeychainStoring) -> AppContainer {
            AppContainer(
                environment: AppEnvironment(
                    baseURL: URL(string: "https://example.invalid"),
                    bundleID: "dev.healthlog.app.tests",
                    appVersion: "0.0.0-test",
                    buildNumber: "0"
                ),
                keychain: keychain,
                passkey: TestPasskeyService(),
                healthKit: MockHealthKitWriter()
            )
        }

        // MARK: - 2. The intent cache follows the server address

        @MainActor
        @Test("2: after a server change the intent client is rebuilt for the new server")
        func intentClientFollowsTheServer() async throws {
            IntentDependencies.resetCacheForTesting()
            defer { IntentDependencies.resetCacheForTesting() }
            let keychain = InMemoryKeychain()
            try keychain.setString(Base.serverA.absoluteString, forKey: KeychainKey.serverURL)
            let outbox = try OutboxQueue(inMemory: true)
            let first = IntentDependencies.resolve(keychain: keychain, sessionConfiguration: .mock(), makeOutbox: { outbox })
            #expect(
                IntentDependencies.resolve(keychain: keychain, sessionConfiguration: .mock(), makeOutbox: { outbox }).api
                    as AnyObject === first.api as AnyObject,
                "same server, same client"
            )

            try keychain.setString(Base.serverB.absoluteString, forKey: KeychainKey.serverURL)
            try keychain.setString("bearer-of-b", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-of-b", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-b", forKey: KeychainKey.userID)
            try keychain.setString(
                #require(CredentialHostBinding.fingerprint(of: Base.serverB)),
                forKey: KeychainKey.credentialHostFingerprint
            )
            let seen = AuthBugHuntRequestLog()
            MockURLProtocol.install { request in
                seen.record(request)
                return Base.response(request, 200, #"{"data":{}}"#)
            }
            let second = IntentDependencies.resolve(keychain: keychain, sessionConfiguration: .mock(), makeOutbox: { outbox })
            try await second.api.sendVoid(Base.probe)

            #expect(seen.hosts == ["b.healthlog.local"])
            #expect(seen.authorizations == ["Bearer bearer-of-b"])
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-of-b")
        }

        // MARK: - 4. The revoke request

        @Test("4: the revoke is fail-fast, single-shot and never reaches the 401 bridge")
        func revokeRequestShape() throws {
            let revoke = AuthService.revokeRequest(refreshToken: "refresh-a")
            #expect(revoke.path == "/api/auth/refresh")
            #expect(revoke.failFast)
            #expect(revoke.maxRetries == 0)
            #expect(!revoke.allowsAuthenticationRecovery)
            let body = try JSONSerialization.jsonObject(with: #require(revoke.body)) as? [String: Any]
            #expect(body?["refreshToken"] as? String == "refresh-a")
            #expect(body?["revoke"] as? Bool == true)
            let fallback = AuthService.revokeRequest(refreshToken: nil)
            #expect(fallback.path == "/api/auth/logout")
            #expect(fallback.failFast && !fallback.allowsAuthenticationRecovery)
        }

        // MARK: - Password change (#199): adopt a returned pair

        @MainActor
        @Test("#199: a token pair returned by a password change is adopted")
        func passwordChangeAdoptsThePair() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-old", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-old", forKey: KeychainKey.refreshToken)
            try keychain.setString("owner-a", forKey: KeychainKey.userID)
            MockURLProtocol.install { request in
                Base.response(request, 200, #"""
                {"data":{"changed":true,"token":"bearer-new","tokenExpiresAt":"2026-12-01T00:00:00.000Z","refreshToken":"refresh-new","refreshTokenExpiresAt":"2027-05-20T10:00:00.000Z"}}
                """#)
            }
            let api = Self.client(keychain)
            let auth = AuthService(api: api, keychain: keychain, passkey: Base.NoopPasskey())
            let store = AccountSecurityStore(
                repo: AccountSecurityRepository(api: api),
                adoptSession: { await auth.adoptRotatedSession($0) }
            )
            await store.changePassword(current: "old-password-1", new: "new-password-12345", confirm: "new-password-12345")
            #expect(store.outcome == .success)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-new")
            #expect(keychain.getString(forKey: KeychainKey.refreshToken) == "refresh-new")
            #expect(keychain.getString(forKey: KeychainKey.userID) == "owner-a")
        }

        @MainActor
        @Test("#199: without X-Device-Id the bearer alone comes back, and it is still adopted")
        func passwordChangeAdoptsABearerAlone() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-old", forKey: KeychainKey.authToken)
            MockURLProtocol.install { request in
                Base.response(request, 200, #"{"data":{"changed":true,"token":"bearer-new","tokenExpiresAt":"2026-12-01T00:00:00.000Z"}}"#)
            }
            let api = Self.client(keychain)
            let auth = AuthService(api: api, keychain: keychain, passkey: Base.NoopPasskey())
            let store = AccountSecurityStore(
                repo: AccountSecurityRepository(api: api),
                adoptSession: auth.rotatedSessionAdopter
            )
            await store.changePassword(current: "old-password-1", new: "new-password-12345", confirm: "new-password-12345")
            #expect(store.outcome == .success)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-new")
        }

        @MainActor
        @Test("#199: the composed app stores the pair and registers for push again")
        func containerWiresTheAdoption() {
            let container = makeContainer(keychain: InMemoryKeychain())
            #expect(container.accountSecurityStore.adoptSession != nil)
        }

        @MainActor
        @Test("#199: an older server's answer leaves the stored pair as it was")
        func passwordChangeWithoutPairKeepsBehaviour() async throws {
            let keychain = InMemoryKeychain()
            try keychain.setString("bearer-old", forKey: KeychainKey.authToken)
            try keychain.setString("refresh-old", forKey: KeychainKey.refreshToken)
            MockURLProtocol.install { request in Base.response(request, 200, #"{"data":{"changed":true}}"#) }
            let adopted = Base.Counter()
            let store = AccountSecurityStore(
                repo: AccountSecurityRepository(api: Self.client(keychain)),
                adoptSession: { _ in adopted.bump() }
            )
            await store.changePassword(current: "old-password-1", new: "new-password-12345", confirm: "new-password-12345")
            #expect(store.outcome == .success)
            #expect(adopted.hits == 0)
            #expect(keychain.getString(forKey: KeychainKey.authToken) == "bearer-old")
        }
    }

    // MARK: - Helpers

    final class EventLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func record(_ event: String) {
            lock.withLock { storage.append(event) }
        }

        var events: [String] {
            lock.withLock { storage }
        }
    }

    final class AuthBugHuntRequestLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [URLRequest] = []
        func record(_ request: URLRequest) {
            lock.withLock { storage.append(request) }
        }

        var hosts: [String] {
            lock.withLock { storage.map { $0.url?.host ?? "" } }
        }

        var authorizations: [String?] {
            lock.withLock { storage.map { $0.value(forHTTPHeaderField: "Authorization") } }
        }
    }

    final class ExpirySequence: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String]
        init(_ values: [String]) {
            self.values = values
        }

        func next() -> String {
            lock.withLock { values.count > 1 ? values.removeFirst() : values[0] }
        }
    }

#endif
