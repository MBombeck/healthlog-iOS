// swiftlint:disable force_unwrapping file_length type_body_length

#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Synchronization
    import Testing

    /// Server 1.50 (HealthLog#1564): an account past its second-factor grace
    /// period gets `403 auth.mfa.enrollment_required` from refresh and from
    /// every route but the account read, sign-out and enrolment. The refresh
    /// token is not consumed. The app holds its requests, keeps the session
    /// and every queued write, and carries on after the person has added a
    /// factor in a browser, without a new sign-in.
    ///
    /// The update path is the prüffall: a device signed in under 1.49 meets a
    /// 1.50 server for the first time with a stored session.
    /// Whether the person has added a factor in the browser yet.
    final class MfaFactorFlag: Sendable {
        private let flag = Mutex(false)

        var isSet: Bool {
            flag.withLock { $0 }
        }

        func set() {
            flag.withLock { $0 = true }
        }
    }

    @Suite("Server 1.50: the second-factor hold keeps the session", .serialized, .mockURLSession)
    struct MfaEnrollmentHoldTests {
        static let protectedPath = "/api/measurements"
        static let mePath = "/api/auth/me"
        static let dueAt = "2026-11-20T10:00:00.000Z"

        static let refusal = #"""
        {"data":null,"error":"Set up two-factor sign-in to continue","meta":{"errorCode":"auth.mfa.enrollment_required"}}
        """#

        static let meRequired = """
        {"data":{"id":"usr_1","mfaEnrollment":{"state":"required","dueAt":"\(dueAt)"}},"error":null}
        """
        static let meNone = #"{"data":{"id":"usr_1","mfaEnrollment":{"state":"none","dueAt":null}},"error":null}"#

        static func refused(_ req: URLRequest) -> (HTTPURLResponse, Data?) {
            RVServer.reply(req, 403, refusal)
        }

        /// A 1.50 server for one account. `enrolled` is the person adding a
        /// factor in the browser; `acceptsBearer` is which bearer the routes
        /// take (the stored one, or only a rotated one).
        static func install(
            wire: RVWire,
            enrolled: MfaFactorFlag,
            acceptsBearer: String? = nil
        ) {
            let accepted: Set<String> = acceptsBearer.map { [$0] } ?? [RVSession.oldBearer, RVSession.newBearer]
            MockURLProtocol.install { req in
                wire.record(req)
                let path = req.url?.path ?? ""
                let hasFactor = enrolled.isSet
                if path == RVServer.refreshPath {
                    return hasFactor ? try RVServer.rotated(req) : refused(req)
                }
                let bearer = (req.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: "")
                guard accepted.contains(bearer) else {
                    return RVServer.reply(req, 401, #"{"data":null,"error":"Unauthorized","meta":{"errorCode":"auth.token.expired"}}"#)
                }
                switch path {
                case mePath:
                    return RVServer.reply(req, 200, hasFactor ? meNone : meRequired)
                case "/api/auth/logout":
                    return RVServer.reply(req, 200, #"{"data":{},"error":null}"#)
                default:
                    return hasFactor ? RVServer.reply(req, 200, #"{"data":{},"error":null}"#) : refused(req)
                }
            }
        }

        private func read(_ session: RVSession, _ path: String = protectedPath) async throws {
            let request: APIRequest<EmptyPayload> = .get(path)
            try await session.api.sendVoid(request)
        }

        // MARK: - 403 on refresh

        @Test("update path: a 403 on refresh keeps the token, raises the hold once and sends no further request")
        func refreshRefusalKeepsTheTokenWithoutALoop() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            let enrolled = MfaFactorFlag()
            let raised = RVCounter()
            await session.api.setMfaEnrollmentHandler { raised.bump() }
            // The stored access token has expired: the server takes only a
            // rotated one, so the first request goes through refresh.
            Self.install(wire: wire, enrolled: enrolled, acceptsBearer: RVSession.newBearer)

            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            for _ in 0 ..< 5 {
                await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            }

            #expect(session.stillSignedIn, "the refresh token is neither spent nor wiped, nobody is signed out")
            #expect(await session.api.isMfaEnrollmentHeld)
            #expect(wire.all.count(where: { $0.path == RVServer.refreshPath }) == 1, "the refresh is not offered again")
            #expect(wire.all.count(where: { $0.path == Self.protectedPath }) == 1, "the five later reads never left the device")
            try await waitUntil { raised.value == 1 }
            #expect(raised.value == 1, "the gate is told once, not once per request")
            #expect(RefreshOutcome.classify(HLError.mfaEnrollmentRequired) == .transient)
        }

        // MARK: - 403 on any route

        @Test("a 403 on a route of the same account holds every route the server refuses, and only those")
        func routeRefusalHoldsTheSession() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            Self.install(wire: wire, enrolled: MfaFactorFlag())

            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session, "/api/medications") }
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session, "/api/insights/summary") }

            #expect(wire.all.map(\.path) == [Self.protectedPath], "one refusal, then nothing more goes out")
            #expect(session.stillSignedIn)

            // What a confined session may still call goes out as before.
            let me: APIRequest<Data> = .get(Self.mePath)
            let (body, _) = try await session.api.download(me)
            #expect(String(data: body, encoding: .utf8)?.contains("required") == true)
            #expect(wire.all.count(where: { $0.path == Self.mePath }) == 1)
        }

        @Test("a sign-in door that answers the code holds nothing: there is no session to hold")
        func signInRefusalHoldsNothing() async throws {
            let session = try await RVSession.signedIn()
            MockURLProtocol.install { Self.refused($0) }
            let login = APIRequest<EmptyPayload>(method: .post, path: "/api/auth/login")
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await session.api.sendVoid(login) }
            #expect(await !session.api.isMfaEnrollmentHeld)
        }

        @Test("the hold belongs to its session: another sign-in is not held")
        func holdEndsWithTheSession() async throws {
            let session = try await RVSession.signedIn()
            Self.install(wire: RVWire(), enrolled: MfaFactorFlag())
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            #expect(await session.api.isMfaEnrollmentHeld)

            try session.keychain.setString("refresh-next-account", forKey: KeychainKey.refreshToken)
            #expect(await !session.api.isMfaEnrollmentHeld)
        }

        @Test("the passable routes are the server's confinement list plus the sign-in doors")
        func passableRoutes() {
            for open in [
                "/api/auth/me", "/api/auth/logout", "/api/auth/me/mfa", "/api/auth/me/mfa/totp/setup",
                "/api/auth/passkey/register-options", "/api/auth/passkeys", "/api/auth/login",
                "/api/auth/mfa/verify", "/api/auth/oidc/native/exchange", "/api/version", "/healthlog/api/auth/me"
            ] {
                #expect(APIClient.passesMfaEnrollmentHold(path: open), "\(open)")
            }
            for held in ["/api/auth/refresh", "/api/measurements", "/api/devices", "/api/auth/password", "/api/auth/me-not"] {
                #expect(!APIClient.passesMfaEnrollmentHold(path: held), "\(held)")
            }
        }

        // MARK: - Erneut prüfen

        @Test("re-check after the factor was added: the gate comes down and the same session carries on")
        @MainActor
        func recheckAfterEnrolment() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            let enrolled = MfaFactorFlag()
            Self.install(wire: wire, enrolled: enrolled)
            let store = MfaEnrollmentGateStore(
                repo: MfaEnrollmentRepository(api: session.api),
                hold: .live(session.api)
            )
            await session.api.setMfaEnrollmentHandler { @Sendable [weak store] in
                await store?.syncWithHold()
            }

            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            try await waitUntil { await MainActor.run { store.isEnforcedByServer } }
            #expect(MfaEnrollmentGateStore.shouldGate(hasLoaded: store.hasLoaded, isEnforcedByServer: store.isEnforcedByServer))

            // Not yet: the gate stays, names the date, and holds again.
            #expect(await store.recheck(userInitiated: true) == false)
            #expect(store.recheckFoundNoFactor)
            #expect(store.requiredSinceDueAt == ISO8601DateFormatter().date(from: "2026-11-20T10:00:00Z"))
            #expect(await session.api.isMfaEnrollmentHeld)

            // The person adds a factor in the browser and comes back.
            enrolled.set()
            #expect(await store.recheck())
            #expect(!store.isRequired)
            #expect(!store.isEnforcedByServer)
            #expect(await !session.api.isMfaEnrollmentHeld)
            try await read(session)
            #expect(session.stillSignedIn, "no new sign-in was needed")
        }

        @Test("re-check with an expired access token renews it through the same refresh token once enrolled")
        @MainActor
        func recheckRenewsTheExpiredToken() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            let enrolled = MfaFactorFlag()
            Self.install(wire: wire, enrolled: enrolled, acceptsBearer: RVSession.newBearer)
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))

            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            await store.syncWithHold()

            #expect(await store.recheck() == false)
            #expect(await session.api.isMfaEnrollmentHeld, "a re-check that finds no factor holds again")
            #expect(wire.all.count(where: { $0.path == RVServer.refreshPath }) == 2, "one refresh per re-check, never more")

            enrolled.set()
            #expect(await store.recheck())
            try await read(session)
            #expect(session.signOuts.value == 0)
            #expect(session.keychain.getString(forKey: KeychainKey.authToken) == RVSession.newBearer)
        }

        // MARK: - Logout

        @Test("sign-out works while held: the session ends, the revoke goes out, the hold goes with it")
        @MainActor
        func logoutWhileHeld() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            Self.install(wire: wire, enrolled: MfaFactorFlag())
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            await store.syncWithHold()

            // The server's sign-out route stays open to a held session.
            let logout = APIRequest<EmptyPayload>(method: .post, path: "/api/auth/logout")
            try await session.api.sendVoid(logout)
            #expect(wire.all.count(where: { $0.path == "/api/auth/logout" }) == 1)

            try session.keychain.remove(forKey: KeychainKey.authToken)
            try session.keychain.remove(forKey: KeychainKey.refreshToken)
            store.clearOnLogout()
            #expect(await !session.api.isMfaEnrollmentHeld)
            #expect(!store.isRequired)
            #expect(!store.isEnforcedByServer)
        }

        @Test("the revoke of a sign-out goes out from a held session and is never refused locally")
        func revokeLeavesAHeldSession() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            Self.install(wire: wire, enrolled: MfaFactorFlag())
            await #expect(throws: HLError.mfaEnrollmentRequired) { try await read(session) }
            #expect(await session.api.isMfaEnrollmentHeld)

            let auth = AuthService(api: session.api, keychain: session.keychain, passkey: TestPasskeyService())
            try await auth.logout()
            await auth.revokeTask?.value

            let revokes = wire.all.filter { $0.path == RVServer.refreshPath }
            #expect(revokes.count == 1, "the revoke of the sign-out left the device")
            #expect(await !session.api.isMfaEnrollmentHeld, "the hold went with the session")
        }

        // MARK: - Outbox

        @Test("the outbox pauses while held: rows stay, uncounted, and go out after the re-check")
        func outboxPausesAndKeepsItsRows() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            let enrolled = MfaFactorFlag()
            Self.install(wire: wire, enrolled: enrolled)
            let outbox = try OutboxQueue(inMemory: true, currentOwnerProvider: { "usr_1" })
            for substance in ["Penicillin", "Naproxen"] {
                try await outbox.enqueue(.init(
                    kind: .createAllergy,
                    payload: JSONEncoder.hlDefault.encode(
                        OutboxQueue.Payloads.CreateAllergy(body: AllergyCreate(substance: substance, category: .medication))
                    ),
                    idempotencyKey: "mfa-hold-\(substance)",
                    ownerUserID: "usr_1",
                    clientEntityId: "optimistic-\(substance)"
                ))
            }
            let api = session.api
            let replay = OutboxReplayService(
                outbox: outbox,
                measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
                moodRepo: MoodRepository(api: api, outbox: outbox),
                medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
                allergiesRepo: AllergiesRepository(api: api, outbox: outbox),
                currentUserProvider: { "usr_1" },
                attemptBackoff: 0
            )

            // First contact with 1.50: the first row meets the refusal, the
            // second never leaves the device.
            await replay.runOnce()
            await replay.runOnce()
            #expect(wire.all.count(where: { $0.path == "/api/allergies" }) == 1)
            let rows = await outbox.snapshot
            #expect(rows.count == 2, "nothing is dropped")
            #expect(rows.allSatisfy { $0.attempts == 0 }, "a held session costs no attempt")
            #expect(await outbox.deadLetterCount == 0, "nothing is dead-lettered")

            // The production gate skips the pass while held.
            let refreshed = RVCounter()
            let gate = OutboxReplaySessionGate.live(
                keychain: session.keychain,
                isHeld: { await api.isMfaEnrollmentHeld },
                refresh: { refreshed.bump() }
            )
            #expect(await gate.admitsPass() == false)
            #expect(refreshed.value == 0)

            // After the factor exists and the re-check lifted the hold.
            enrolled.set()
            await api.releaseMfaEnrollmentHold()
            #expect(await gate.admitsPass())
            await replay.runOnce()
            #expect(wire.all.count(where: { $0.path == "/api/allergies" }) == 3, "both rows go out")
        }

        @Test("a write refused for the second factor is kept for later and held without counting")
        func errorClassification() {
            let error = HLError.mfaEnrollmentRequired
            #expect(error.shouldPersistToOutbox)
            #expect(error.isAuthenticationHold)
            #expect(!error.isRetriable, "not re-sent inside the request")
            #expect(HealthKitBatchRejection.classify(error) == .retry)
        }

        @Test("/me with state required carries its date into the reading")
        func meReadingCarriesTheDate() throws {
            let reading = try #require(MfaEnrollmentRepository.projection(from: Data(Self.meRequired.utf8))?.reading)
            #expect(reading.status == .required)
            #expect(reading.requiredSinceDueAt == ISO8601DateFormatter().date(from: "2026-11-20T10:00:00Z"))
            let legacy = try #require(
                MfaEnrollmentRepository.projection(from: Data(#"{"data":{"mfaEnrollmentRequired":true}}"#.utf8))?.reading
            )
            #expect(legacy.status == .required)
            #expect(legacy.requiredSinceDueAt == nil)
        }

        /// Server 1.50 (26.11.): past the due date a
        /// sign-in token keeps working on every route; `required` only means
        /// a new sign-in would be refused. The read must neither hold the
        /// client nor raise the gate; the dashboard notice says it instead.
        @Test("/me required without a refusal holds nothing and raises no gate, only the notice")
        @MainActor
        func meRequiredAloneDoesNotHold() async throws {
            let session = try await RVSession.signedIn()
            let wire = RVWire()
            // Server 1.50: `/me` says required, every route still serves the token.
            MockURLProtocol.install { req in
                wire.record(req)
                if req.url?.path == Self.mePath { return RVServer.reply(req, 200, Self.meRequired) }
                return RVServer.reply(req, 200, #"{"data":{},"error":null}"#)
            }
            let store = MfaEnrollmentGateStore(repo: MfaEnrollmentRepository(api: session.api), hold: .live(session.api))
            await store.refresh()

            #expect(store.hasLoaded)
            #expect(store.isRequired)
            #expect(!store.isEnforcedByServer)
            #expect(store.requiredSinceDueAt == ISO8601DateFormatter().date(from: "2026-11-20T10:00:00Z"))
            #expect(await !session.api.isMfaEnrollmentHeld, "the token still works, nothing is held")
            #expect(!MfaEnrollmentGateStore.shouldGate(hasLoaded: store.hasLoaded, isEnforcedByServer: store.isEnforcedByServer))
            #expect(MfaEnrollmentGateStore.showsRequiredNotice(
                hasLoaded: store.hasLoaded,
                isRequired: store.isRequired,
                isEnforcedByServer: store.isEnforcedByServer
            ))
            try await read(session)
            #expect(wire.all.count(where: { $0.path == Self.protectedPath }) == 1, "the route request went out")
            #expect(session.stillSignedIn)
        }

        private func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
            for _ in 0 ..< 100 {
                if await condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

#endif

// swiftlint:enable force_unwrapping file_length type_body_length
