import Foundation

/// #37 / v1.23.0 — the second factors the server can challenge a password
/// login with. Decoded leniently from the login `meta.methods` list; unknown
/// strings are dropped at the call site so a future server-added method never
/// breaks the decode.
public enum MfaMethod: String, Sendable, Equatable, CaseIterable {
    case totp
    case recovery
    case webauthn
}

/// The outcome of `POST /api/auth/login`. The 200 body is
/// `anyOf [LoginResponse, MfaRequiredResponse]`: either a full token bundle
/// (``session``) or a "password accepted, second factor required" challenge
/// (``mfaRequired``). Before #37 the MFA branch fell through to a raw decode
/// and threw a misleading "no Bearer token" error, hard-locking every
/// MFA-enrolled user out of the native app.
public enum LoginOutcome: Sendable {
    case session(AuthSession)
    case mfaRequired(ticket: String, methods: [MfaMethod])
}

public actor AuthService {
    // Internal, not `private`: Swift's `private` is file-scoped and the
    // blanked-identity repair lives in `AuthService+IdentityRecovery.swift`.
    // Still actor-isolated; no caller reaches either without awaiting the actor.
    let api: APIClientProtocol
    let keychain: KeychainStoring
    private let passkey: PasskeyServiceProtocol
    /// Background time around `POST /api/auth/refresh` (#1741). The server
    /// rotates the refresh token on every call; a suspension between the send
    /// and the Keychain write keeps the spent token, and the next refresh is a
    /// replay (`401 auth.refresh.reuse`) that signs the person out. Internal so
    /// the refresh extension can read it.
    let refreshLease: any BackgroundExecutionLeasing

    /// Monotonic lease for suspended credential writes. A refresh captures the
    /// current value before its network hop and may persist only if no confirmed
    /// account deletion advanced the boundary in the meantime.
    private(set) var credentialPersistenceGeneration: UInt64 = 0

    /// The web-login route verdict, remembered per host so the auth
    /// step probes on step transitions rather than on renders. Keyed on the
    /// host it was measured against: re-targeting the app at another server
    /// re-asks instead of reusing a verdict about somebody else's instance.
    var cachedWebLoginRouteStatus: (host: String?, status: WebLoginRouteStatus)?

    /// `refreshLease` defaults to the unconditional lease (tests, extensions);
    /// the app's composition root hands in the UIKit background-task lease.
    public init(
        api: APIClientProtocol,
        keychain: KeychainStoring,
        passkey: PasskeyServiceProtocol,
        refreshLease: any BackgroundExecutionLeasing = UnconditionalBackgroundExecutionLease()
    ) {
        self.api = api
        self.keychain = keychain
        self.passkey = passkey
        self.refreshLease = refreshLease
    }

    public var isAuthenticated: Bool {
        keychain.getString(forKey: KeychainKey.authToken) != nil
    }

    // MARK: - Email/Password

    public func login(email: String, password: String) async throws -> LoginOutcome {
        struct Body: Encodable {
            let email: String
            let password: String
        }
        // Server liefert bei `X-Client-Type: native` (von APIClient gesetzt)
        // `{ user, token, tokenExpiresAt }` zurück.
        // `maxRetries: 0` — auth endpoints rate-limit aggressively (5/15min);
        // a user-action must equal one network call. `failFast: true` →
        // APIClient's no-wait-for-connectivity auth session, so a no-network
        // sign-in fails the door immediately.
        let req: APIRequest<NativeLoginResponse> = try .post(
            "/api/auth/login",
            body: Body(email: email, password: password),
            maxRetries: 0,
            failFast: true
        )
        // Read the envelope's `meta` (not just `data`). The 200 is
        // `anyOf [LoginResponse, MfaRequiredResponse]`; an MFA-enrolled user's
        // password login returns `data: null` + `meta.mfaRequired: true`. The
        // mfaTicket is **sensitive** — it is held transiently by the caller and
        // never logged here.
        let issuer = await credentialIssuer()
        let (payload, meta) = try await api.sendEnvelope(req)
        if let meta, meta.mfaRequired == true {
            // A challenge MUST carry its ticket; a `mfaRequired:true` with a
            // missing `mfaTicket` is a malformed server response. Surface it as an
            // explicit error instead of falling through to the old "no Bearer
            // token" message (which misleads the user into a credentials retry).
            guard let ticket = meta.mfaTicket else {
                throw HLError.unknown(String(localized: "auth.error.incompleteResponse")) // mfaRequired, no ticket
            }
            let methods = (meta.methods ?? []).compactMap(MfaMethod.init(rawValue:))
            return .mfaRequired(ticket: ticket, methods: methods)
        }
        guard let payload else {
            throw HLError.unknown(String(localized: "auth.error.incompleteResponse")) // no token in the body
        }
        let session = try payload.asAuthSession()
        try persist(session, issuedBy: issuer)
        return .session(session)
    }

    /// Completes a TOTP / recovery-code second-factor challenge against
    /// `POST /api/auth/mfa/verify`. The response `data` is the SAME
    /// `AccessRefreshBundle` the password path issues, so it decodes through the
    /// existing ``NativeLoginResponse`` DTO unchanged → persists the session and
    /// returns it, exactly like ``login`` does on the no-MFA path.
    ///
    /// `maxRetries: 0` + `failFast: true` — same rate-limit / no-wait-for-
    /// connectivity discipline as `login`. `rememberDevice` is web-cookie-only
    /// trust the native Bearer client can't persist, so it is **omitted** when
    /// `false` (the default) rather than promising a no-op device-trust.
    /// The `code` + `ticket` are sensitive — never logged.
    public func verifyMFA(
        ticket: String,
        method: MfaMethod,
        code: String,
        rememberDevice: Bool = false
    ) async throws -> AuthSession {
        struct Body: Encodable {
            let mfaTicket: String
            let method: String
            let code: String
            let rememberDevice: Bool?
        }
        // Only `totp` / `recovery` reach this endpoint; webauthn goes through
        // `mfaWebauthnVerify`. Map anything unexpected to `totp` defensively.
        let serverMethod = method == .recovery ? "recovery" : "totp"
        let req: APIRequest<NativeLoginResponse> = try .post(
            "/api/auth/mfa/verify",
            body: Body(
                mfaTicket: ticket,
                method: serverMethod,
                code: code,
                rememberDevice: rememberDevice ? true : nil
            ),
            maxRetries: 0,
            failFast: true
        )
        let issuer = await credentialIssuer()
        let response = try await api.send(req)
        let session = try response.asAuthSession()
        try persist(session, issuedBy: issuer)
        return session
    }

    /// #49 / v1.30.11 — exchanges a native OIDC one-time handoff code (from the
    /// `healthlog://oidc-callback?code=hlh_…` redirect) for the STANDARD native
    /// token bundle at `POST /api/auth/oidc/native/token`. The body carries the
    /// opaque `code` + the app's in-memory PKCE `codeVerifier`; the exchange also
    /// pins `X-Client-Type: native` explicitly (the server requires the native
    /// transport, and it makes the header contract-visible even though the client
    /// sets it globally). The `data` is the SAME `AccessRefreshBundle` password /
    /// passkey login issues, so it decodes through the existing
    /// ``NativeLoginResponse`` DTO unchanged → persists the session and returns it.
    ///
    /// **Exchange exactly once.** `maxRetries: 0` keeps this to a single network
    /// call — a replayed/consumed code revokes the freshly-issued pair server-side
    /// (interception containment), so any failure (single generic 401) is a login
    /// failure the caller surfaces, never a retry. `failFast: true` matches the
    /// other interactive auth legs. The `code` + `codeVerifier` + tokens are
    /// sensitive — never logged.
    public func oidcNativeTokenExchange(code: String, codeVerifier: String) async throws -> AuthSession {
        struct Body: Encodable {
            let code: String
            let codeVerifier: String
        }
        let bodyData = try JSONEncoder.hlDefault.encode(Body(code: code, codeVerifier: codeVerifier))
        let req = APIRequest<NativeLoginResponse>(
            method: .post,
            path: "/api/auth/oidc/native/token",
            body: bodyData,
            extraHeaders: ["X-Client-Type": "native"],
            maxRetries: 0,
            failFast: true
        )
        let issuer = await credentialIssuer()
        let response = try await api.send(req)
        let session = try response.asAuthSession()
        try persist(session, issuedBy: issuer)
        return session
    }

    /// Completes a WebAuthn (security-key / platform-passkey) second
    /// factor. Two legs, both presenting the login `mfaTicket`:
    /// 1. `POST /api/auth/mfa/webauthn/verify/options` → assertion options +
    ///    `challengeId`.
    /// 2. `passkey.assert(...)` (REUSED verbatim — the exact assertion ceremony
    ///    the passkey login already runs, zero `PasskeyService` change).
    /// 3. `POST /api/auth/mfa/webauthn/verify` → the SAME `AccessRefreshBundle`,
    ///    decoded via the existing ``NativeLoginResponse`` DTO.
    ///
    /// WebAuthn is RP-bound to the app's associated domain, so the **caller**
    /// gates this on the default host + `methods.contains(.webauthn)` (same gate
    /// as the passkey login CTA). TOTP/recovery is the universal fallback.
    /// - Parameter rememberDevice: parity item 2.4. The security-key verify
    ///   route accepts the same trusted-device opt-in as the TOTP route
    ///   (`src/app/api/auth/mfa/webauthn/verify/route.ts:64, 136-137`), so the
    ///   toggle on the challenge sheet applies to both factors rather than
    ///   silently doing nothing when the user completes with a key.
    public func mfaWebauthnVerify(
        ticket: String,
        presentationAnchor: ASPresentationAnchorProvider,
        rememberDevice: Bool = false
    ) async throws -> AuthSession {
        struct OptionsBody: Encodable {
            let mfaTicket: String
        }
        let optsReq: APIRequest<MfaWebauthnOptionsResponse> = try .post(
            "/api/auth/mfa/webauthn/verify/options",
            body: OptionsBody(mfaTicket: ticket),
            maxRetries: 0,
            failFast: true
        )
        let optsResponse = try await Self.withTimeout(seconds: 12) {
            try await self.api.send(optsReq)
        }

        let assertion = try await passkey.assert(
            challenge: optsResponse.options.challenge,
            rpId: optsResponse.options.rpId,
            allowCredentialIDs: optsResponse.options.allowCredentials?.map(\.id) ?? [],
            anchor: presentationAnchor
        )

        struct VerifyBody: Encodable {
            let mfaTicket: String
            let challengeId: String
            let credential: WebAuthnAssertionDTO
            /// Omitted (rather than sent as `false`) when the user did not opt
            /// in, matching the TOTP body's convention above so the wire shape
            /// stays identical to what the server's zod schema expects as a
            /// default.
            let rememberDevice: Bool?
        }
        let body = VerifyBody(
            mfaTicket: ticket,
            challengeId: optsResponse.challengeId,
            credential: WebAuthnAssertionDTO(
                id: assertion.credentialID,
                rawId: assertion.credentialID,
                type: "public-key",
                response: .init(
                    clientDataJSON: assertion.clientDataJSON,
                    authenticatorData: assertion.authenticatorData,
                    signature: assertion.signature,
                    userHandle: assertion.userHandle
                )
            ),
            rememberDevice: rememberDevice ? true : nil
        )
        let verifyReq: APIRequest<NativeLoginResponse> = try .post(
            "/api/auth/mfa/webauthn/verify",
            body: body,
            maxRetries: 0,
            failFast: true
        )
        let issuer = await credentialIssuer()
        let response = try await Self.withTimeout(seconds: 12) {
            try await self.api.send(verifyReq)
        }
        let session = try response.asAuthSession()
        try persist(session, issuedBy: issuer)
        return session
    }

    /// Two-stage native registration per `05-auth-flows.md §3` /  `M2-A11 §6.1`:
    /// server's `POST /api/auth/register` returns `201` with `{ user }` but no
    /// token (web is cookie-based), so iOS chains a `POST /api/auth/login`
    /// against the same credentials for the Bearer token. Both rate-limited
    /// (5/15min/IP) → `maxRetries: 0` (one user-action == one network call).
    /// `inviteToken` (server invite `hlv_<64 hex>`)
    /// is threaded into the register body. The server's `registerSchema` accepts
    /// it as an optional field; on a closed-registration instance it is the door
    /// key (missing/invalid → `403`), on an open instance it is consumed for
    /// ledger correctness. Omitted from the JSON when `nil` (synthesized
    /// `Encodable` uses `encodeIfPresent` for optionals). The token is sensitive
    /// — it never appears in any log line on this path.
    public func register(
        email: String,
        username: String,
        password: String,
        timezone: String = TimeZone.current.identifier,
        inviteToken: String? = nil,
        setupToken: String? = nil
    ) async throws -> AuthSession {
        let registerReq: APIRequest<EmptyPayload> = try .post(
            "/api/auth/register",
            body: RegisterRequestBody(
                email: email,
                username: username,
                password: password,
                timezone: timezone,
                inviteToken: inviteToken,
                setupToken: setupToken
            ),
            maxRetries: 0,
            failFast: true // Interactive auth door, fail fast on no connectivity.
        )
        try await api.sendVoid(registerReq)
        // Server returned 201 — chain login to get the Bearer token. A freshly
        // registered account cannot yet have a second factor enrolled (MFA setup
        // is a post-registration, cookie-only flow), so the chained login must
        // resolve to `.session`. If the server ever challenges here, treat it as
        // an error rather than silently dropping the new account into a dead end.
        switch try await login(email: email, password: password) {
        case let .session(session):
            return session
        case .mfaRequired:
            throw HLError.unknown(String(localized: "auth.error.incompleteResponse")) // MFA on a new account
        }
    }

    /// Probe `GET /api/auth/registration-status` to check whether the
    /// currently-targeted server allows new registrations. Self-hosted
    /// instances frequently disable registration after bootstrapping; the
    /// onboarding UI hides the "Neues Konto" affordance accordingly.
    /// Un-authenticated route, safe to call before any login attempt.
    public func registrationEnabled() async -> Bool {
        // On failure: assume enabled. The actual registration call will
        // surface the precise reason if disabled (409 with a clear message).
        await registrationStatus().registrationEnabled
    }

    /// Probe `GET /api/auth/oidc/status` so the auth step renders
    /// only the doors this instance actually opens. Un-authenticated, pure env
    /// reads server-side ("nothing here can throw" — `oidc/status/route.ts`),
    /// safe to call before any login attempt.
    ///
    /// Before this, iOS rendered the SSO button unconditionally *and* always
    /// rendered password + passkey + register: an instance without an IdP
    /// showed a dead SSO button, and an `OIDC_ONLY` instance showed three CTAs
    /// the server refuses.
    ///
    /// Failure → ``OidcStatus/unknown`` (show everything), never a lockout.
    public func oidcStatus() async -> OidcStatus {
        struct Response: Decodable {
            let enabled: Bool
            let buttonLabel: String?
            let only: Bool
        }
        let req: APIRequest<Response> = APIRequest(
            method: .get,
            path: "/api/auth/oidc/status",
            maxRetries: 0,
            failFast: true // Onboarding pre-flight, fail fast on no connectivity.
        )
        do {
            let resp = try await api.send(req)
            return OidcStatus(enabled: resp.enabled, buttonLabel: resp.buttonLabel, only: resp.only)
        } catch {
            return .unknown
        }
    }

    public func logout() async throws {
        // Best-effort revoke des Refresh-Tokens auf dem Server (`05-auth-flows.md
        // §8.1`): wenn vorhanden, schicken wir `{ refreshToken, revoke: true }`,
        // sonst Fallback auf den (cookie-orientierten) `/logout`-Pfad. Beide
        // Fehler werden geschluckt — Keychain-Wipe passiert immer.
        // D3 #2: zuerst die eigene Gerätezeile samt APNs-Token löschen, solange
        // die Sitzung noch gilt; danach widerrufen.
        await deleteOwnDeviceRow()
        // Befund 4 (BUGHUNT-2-AUTH): the device forgets the session first and
        // tells the server afterwards. The revoke used to run before the wipe on
        // the patient session (waits for connectivity, 60 s), so without a
        // network the sign-out spun for a minute with tokens and data still on
        // the device, and closing the app then left the person signed in. The
        // revoke's body carries the token it ends, so it needs no bearer and can
        // go after the wipe, fail-fast, without holding up the sign-out.
        let revoke = Self.revokeRequest(refreshToken: keychain.getString(forKey: KeychainKey.refreshToken))
        // Owner: Composition-Root setzt `onLogoutCleanup` (siehe AppContainer), damit
        // iOS-only Side-Effects (HK-Anchor-Wipe per User-Partition) hier einhängen
        // können, ohne dass `HealthLogCore` selbst die HK-Symbole kennen muss.
        let previousUserID = try invalidateAndWipeSessionCredentials()
        let api = api
        revokeTask = Task.detached(priority: .utility) {
            _ = try? await api.sendVoid(revoke)
        }
        if let cleanup = onLogoutCleanup {
            await cleanup(previousUserID)
        }
    }

    /// The server half of a sign-out, best effort: `{ refreshToken, revoke:
    /// true }` when the device held one, else the cookie-era `/logout`.
    /// Fail-fast (never waits for connectivity), no retries, and no
    /// authentication recovery: its 401 is not a reason to touch whatever
    /// session exists by the time it answers.
    nonisolated static func revokeRequest(refreshToken: String?) -> APIRequest<EmptyPayload> {
        let fallback = APIRequest<EmptyPayload>(
            method: .post,
            path: "/api/auth/logout",
            maxRetries: 0,
            failFast: true,
            allowsAuthenticationRecovery: false
        )
        guard let refreshToken else { return fallback }
        struct RevokeBody: Encodable {
            let refreshToken: String
            let revoke: Bool
        }
        guard let body = try? JSONEncoder().encode(RevokeBody(refreshToken: refreshToken, revoke: true)) else {
            return fallback
        }
        return APIRequest(
            method: .post,
            path: "/api/auth/refresh",
            body: body,
            maxRetries: 0,
            failFast: true,
            allowsAuthenticationRecovery: false
        )
    }

    /// Optional hook that fires AFTER the keychain wipe of token/refresh/userID
    /// during `logout()` (and the same shape is used by the 401-bridge in
    /// `AuthStore.handleUnauthorized`). Receives the User-ID that WAS associated
    /// with this session — the Composition-Root uses it to wipe the per-user
    /// HK-Anchor-Partition.
    public func setOnLogoutCleanup(_ cleanup: (@Sendable (String?) async -> Void)?) {
        onLogoutCleanup = cleanup
    }

    var onLogoutCleanup: (@Sendable (String?) async -> Void)?

    /// The server revoke the last ``logout()`` sent after the local wipe
    /// (Befund 4). The sign-out does not wait for it; the next authentication
    /// transition does (`AuthStore.beginAuthenticationTransition`).
    private(set) var revokeTask: Task<Void, Never>?

    // MARK: - Passkey (WebAuthn)

    public func passkeyLogin(presentationAnchor: ASPresentationAnchorProvider) async throws -> AuthSession {
        // Server-Form: `{ options: PublicKeyCredentialRequestOptionsJSON, challengeId }`.
        // `maxRetries: 0` for the same rate-limit reason as `/api/auth/login`.
        // `failFast: true` → no-wait-for-connectivity auth session
        // (immediate `HLError.offline` with no network); the `withTimeout(12s)`
        // race below stays as a watchdog for the slow-but-CONNECTED case.
        let optsReq: APIRequest<PasskeyLoginOptionsResponse> = APIRequest(
            method: .post,
            path: "/api/auth/passkey/login-options",
            maxRetries: 0,
            failFast: true
        )
        let optsResponse = try await Self.withTimeout(seconds: 12) {
            try await self.api.send(optsReq)
        }

        let assertion = try await passkey.assert(
            challenge: optsResponse.options.challenge,
            rpId: optsResponse.options.rpId,
            allowCredentialIDs: optsResponse.options.allowCredentials?.map(\.id) ?? [],
            anchor: presentationAnchor
        )

        // Server-Form: `{ challengeId, credential: AuthenticationResponseJSON }`.
        struct VerifyBody: Encodable {
            let challengeId: String
            let credential: WebAuthnAssertionDTO
        }
        let body = VerifyBody(
            challengeId: optsResponse.challengeId,
            credential: WebAuthnAssertionDTO(
                id: assertion.credentialID,
                rawId: assertion.credentialID,
                type: "public-key",
                response: .init(
                    clientDataJSON: assertion.clientDataJSON,
                    authenticatorData: assertion.authenticatorData,
                    signature: assertion.signature,
                    userHandle: assertion.userHandle
                )
            )
        )
        let verifyReq: APIRequest<NativeLoginResponse> = try .post(
            "/api/auth/passkey/login-verify",
            body: body,
            maxRetries: 0,
            failFast: true // Same fail-fast auth session as login-options.
        )
        let issuer = await credentialIssuer()
        let response = try await Self.withTimeout(seconds: 12) { // belt-and-suspenders watchdog
            try await self.api.send(verifyReq)
        }
        let session = try response.asAuthSession()
        try persist(session, issuedBy: issuer)
        return session
    }

    /// Belt-and-suspenders timeout race scoped to the passkey-login legs.
    /// #96 moved the no-connectivity case to APIClient's fail-fast auth
    /// session; this still guards the slow-but-connected server case, racing
    /// the network op against a `Task.sleep` budget (first finisher wins, the
    /// loser is cancelled) and throwing a passkey-specific "server unreachable"
    /// `HLError` on timeout. Swift-6 strict-concurrency clean.
    private static func withTimeout<T: Sendable>(
        seconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw HLError.unknown(String(localized: "Server unreachable — passkey sign-in failed."))
            }
            // First child to finish wins; `next()` rethrows its error (timeout
            // or network). Cancel the remaining child before returning.
            guard let result = try await group.next() else {
                throw HLError.unknown(String(localized: "Server unreachable — passkey sign-in failed."))
            }
            group.cancelAll()
            return result
        }
    }

    // Passkey **enrolment** is intentionally absent (CU-15 / catchup-v134 A5).
    //
    // `POST /api/auth/passkey/register-options` and `register-verify` became
    // **cookie-only** (`requireCookieAuth()`) on server v1.34.1 and additionally
    // demand a body carrying either `{ method: "passkey" | "webauthn" }` (which
    // starts a re-proof) or a full step-up proof. A pure Bearer client — which
    // is what this service is — gets `401 "Fresh existing-factor proof
    // required"` on the very first leg, so the native enrolment ceremony could
    // never complete. It was removed rather than left in place to 401.
    //
    // Passkey **login** (`login-options` / `login-verify`) is unaffected and
    // stays exactly as it is above; so do the Bearer-reachable management verbs
    // in `PasskeyRepository` (list / rename / revoke, all on `requireAuth()`).
    // New credentials are registered in the web UI — `PasskeyManagementScreen`
    // links to `<configured server>/settings/security`.
    //
    // Bringing enrolment back natively means implementing the cookie/re-proof
    // handshake (a web-view auth handoff or a step-up-proof-carrying client),
    // which is its own project against the new contract — not a patch here.

    // MARK: - Refresh

    /// Ruft `POST /api/auth/refresh` auf und klassifiziert das Ergebnis
    /// dreiwertig (siehe ``RefreshOutcome``):
    ///
    /// - ``RefreshOutcome/refreshed`` — neues Token-Paar persistiert, Caller
    ///   wiederholt mit frischem Bearer.
    /// - ``RefreshOutcome/authFailure`` — Server hat den Refresh-Token als tot
    ///   verworfen (`401` mit `revoked` / `reuse` / `invalid`, Server v1.7.0
    ///   errorCodes `auth.refresh.*`). Session muss abgerissen werden → Caller
    ///   feuert `onUnauthorized`.
    /// - ``RefreshOutcome/transient`` — Netzwerk/Offline/5xx/Rate-Limit und
    ///   jedes andere 4xx (Proxy, WAF, fehlerhafte Anfrage). Token
    ///   ist mit hoher Wahrscheinlichkeit noch gültig; **kein** Logout. Das ist
    ///   die 401-Cascade-Schutzschicht: ein transienter Refresh-Fehler darf
    ///   nicht in einen Spurious-Logout-Storm kippen (siehe `05-auth-flows.md
    ///   §3 + §6` + R4-Offline-Groundwork).
    ///
    /// **Kein lokaler Refresh-Token** wird als ``transient`` behandelt: wir
    /// haben schlicht nichts zum Refreshen, aber das ist kein Server-Verdikt
    /// über die Gültigkeit des aktuellen Bearer — der Caller soll daraus nicht
    /// ausloggen (der ursprüngliche 401 trägt den Logout, falls der Server den
    /// Bearer selbst verwirft).
    public func refresh() async -> RefreshOutcome {
        guard let refreshToken = keychain.getString(forKey: KeychainKey.refreshToken) else {
            return .transient
        }
        let capturedPersistenceGeneration = credentialPersistenceGeneration
        struct Body: Encodable { let refreshToken: String }
        // `maxRetries: 0` — `/api/auth/refresh` ist rate-limited (60/15min/IP)
        // und ein zweiter Request mit demselben one-time-use-Token wäre ein
        // sofortiger 401 + revokeAllForUser. Wir müssen jeden Refresh als
        // genau einen Network-Call halten.
        // Fail-fast auth session (no-connectivity → `.transient` at once).
        // Never without `X-Device-Id` (v1.39.3 answers a device-
        // bound token without it `401 auth.refresh.invalid` → sign-out).
        guard let deviceID = await deviceIDForRefresh(),
              let req: APIRequest<NativeLoginResponse> = try? Self.refreshRequest(
                  body: Body(refreshToken: refreshToken),
                  deviceID: deviceID
              ) else
        {
            return .transient
        }
        return await leasedRefresh(
            req,
            sentRefreshToken: refreshToken,
            generation: capturedPersistenceGeneration
        )
    }

    /// The send, the classification and the Keychain write of one refresh,
    /// with nothing in between: the rotated pair is persisted in the same
    /// actor turn the response arrives in. Runs inside ``leasedRefresh``.
    func sendRefresh(
        _ req: APIRequest<NativeLoginResponse>,
        sentRefreshToken: String,
        generation capturedPersistenceGeneration: UInt64
    ) async -> RefreshOutcome {
        do {
            let issuer = await credentialIssuer()
            let response = try await api.send(req)
            let session = try response.asAuthSession()
            guard capturedPersistenceGeneration == credentialPersistenceGeneration else {
                HLLog.auth.notice("Refresh response discarded after account-boundary invalidation.")
                return .transient
            }
            try persist(session, issuedBy: issuer, isRotation: true)
            return .refreshed
        } catch {
            // #191: a lost refresh race adopts the winner's stored pair.
            let outcome = await RefreshOutcome.isSuperseded(error)
                ? adoptWinnerOfRefreshRace(sentRefreshToken: sentRefreshToken, generation: capturedPersistenceGeneration)
                : RefreshOutcome.classify(error)
            HLLog.auth.warning(
                "Refresh fehlgeschlagen (\(String(describing: outcome), privacy: .public)): \(String(describing: error), privacy: .private)"
            )
            return outcome
        }
    }

    // MARK: - Persistence

    /// Atomar persistiertes Credential-Set: entweder ALLE fünf Keychain-Slots
    /// (Bearer, Refresh, Access-Expiry, Refresh-Expiry, User-ID) landen mit
    /// den neuen Werten, oder die vorherigen Werte bleiben unangetastet.
    ///
    /// Hintergrund (Security-Audit v0629 H-3): die alte Implementierung hat die
    /// fünf Slots seriell mit `try` geschrieben. Ein partieller Fehlschlag
    /// (z.B. neuer Bearer landet, neuer Refresh wirft) hätte einen STALEN
    /// Refresh-Token zusammen mit einem frischen Access-Token hinterlassen.
    /// Beim nächsten `/api/auth/refresh` sieht der Server den verbrauchten
    /// Refresh-Token → `revokeAllForUser` → Logout auf allen Geräten.
    ///
    /// Strategie: vor dem Schreiben einen Snapshot der bestehenden Werte
    /// ziehen, dann sequenziell schreiben. Wirft irgendein Write, rollen wir
    /// alle bereits geschriebenen Keys auf den Snapshot zurück und werfen
    /// den ursprünglichen Fehler weiter. So bleibt der vorherige Credential-Satz
    /// konsistent oder der neue komplett, nie ein Mix.
    private func persist(_ session: AuthSession, issuedBy issuer: URL?, isRotation: Bool = false) throws {
        // Zu schreibende Felder (Reihenfolge ist nicht semantisch wichtig, aber
        // stabil für Rollback-Tests). Optionale Felder werden auf den
        // vorherigen Wert "geschrieben" (= unverändert) wenn die Session
        // keinen liefert, damit Rollback-Symmetrie gilt.
        let isoFormatter = ISO8601DateFormatter()
        var pendingWrites: [(key: String, value: String)] = []
        pendingWrites.append((KeychainKey.authToken, session.token))
        // The issuing origin travels with the tokens, under the same rollback.
        if let fingerprint = CredentialHostBinding.fingerprint(of: issuer) {
            pendingWrites.append((KeychainKey.credentialHostFingerprint, fingerprint))
        }
        if let refresh = session.refreshToken {
            pendingWrites.append((KeychainKey.refreshToken, refresh))
        }
        if let expires = session.expiresAt {
            pendingWrites.append((KeychainKey.accessTokenExpiresAt, isoFormatter.string(from: expires)))
        }
        // Befund 7: a rotation that hands back the expiry it replaced has
        // reached the end of its refresh family. Read before the write below.
        pendingWrites.append(contentsOf: stalledExpiryWrites(for: session, isRotation: isRotation, formatter: isoFormatter))
        if let refreshExpires = session.refreshTokenExpiresAt {
            pendingWrites.append((KeychainKey.refreshTokenExpiresAt, isoFormatter.string(from: refreshExpires)))
        }
        // The same guard the `userDisplayName` write below has carried
        // all along, against the same input. The refresh route answers without
        // a `user` block (contract, W2a-A2 §3.1), so `asAuthSession()` hands us
        // a stub `User(id: "")`. Harmless until Phase 06 made this slot a GATE:
        // `setString("")` is a successful upsert, so every lease-fenced store
        // (dashboard summary, medications, measurements, profile) then trims an
        // empty owner id, records `.leaseUnavailable` and returns WITHOUT
        // ISSUING ANY REQUEST — publishing no error either, so the metrics
        // section resolves to a permanent `.skeleton` that survives restarts
        // and updates. A session with no id carries no news about the identity.
        if let resolvedUserID = session.user.id.trimmedNonEmptyHint {
            pendingWrites.append((KeychainKey.userID, resolvedUserID))
        }
        // Cold-launch avatar seed: persist the best-available identity label
        // (displayName → username → email-local-part) so `bootstrap()` can
        // build a NAMED `User` and the avatar paints real initials instead of
        // `"?"` before the server profile round-trips. Only written when the
        // session actually carries a name — the refresh path hands us a stub
        // user (empty id, nil fields), and we must not clobber a good hint
        // with an empty one. Stays in the Keychain, never leaves the device.
        if let nameHint = Self.identityHint(for: session.user) {
            pendingWrites.append((KeychainKey.userDisplayName, nameHint))
        }

        // Snapshot der vorherigen Werte ausschließlich für die Keys, die wir
        // tatsächlich überschreiben — sonst würde ein Rollback Felder auf
        // `nil` zwingen, die wir nie angefasst haben.
        var snapshot: [String: String?] = [:]
        for (key, _) in pendingWrites {
            snapshot[key] = keychain.getString(forKey: key)
        }

        var writtenKeys: [String] = []
        do {
            for (key, value) in pendingWrites {
                try keychain.setString(value, forKey: key)
                writtenKeys.append(key)
            }
        } catch {
            // Rollback: vorherige Werte wiederherstellen für jeden bereits
            // geschriebenen Slot. Rollback-Fehler werden geschluckt — wir
            // können nicht "doppelt failen" und der ursprüngliche Fehler hat
            // Priorität für den Aufrufer.
            for key in writtenKeys {
                if let previous = snapshot[key], let prevValue = previous {
                    try? keychain.setString(prevValue, forKey: key)
                } else {
                    try? keychain.remove(forKey: key)
                }
            }
            HLLog.auth.error("Keychain-persist partial failure, rolled back: \(String(describing: error), privacy: .private)")
            throw error
        }
        removeStalledExpiryMarker(unlessWrittenIn: pendingWrites)
    }

    /// The marker write of Befund 7: one entry when this rotation handed back
    /// the refresh expiry it replaced, none otherwise.
    private func stalledExpiryWrites(
        for session: AuthSession,
        isRotation: Bool,
        formatter: ISO8601DateFormatter
    ) -> [(key: String, value: String)] {
        guard isRotation, let next = session.refreshTokenExpiresAt,
              Self.expiryStalled(previous: keychain.getString(forKey: KeychainKey.refreshTokenExpiresAt), next: next) else { return [] }
        return [(KeychainKey.refreshTokenExpiryStalled, formatter.string(from: next))]
    }

    /// A sign-in starts a new family and a growing expiry is no end in sight:
    /// either way the marker of a stalled one goes.
    private func removeStalledExpiryMarker(unlessWrittenIn writes: [(key: String, value: String)]) {
        guard !writes.contains(where: { $0.key == KeychainKey.refreshTokenExpiryStalled }) else { return }
        try? keychain.remove(forKey: KeychainKey.refreshTokenExpiryStalled)
    }

    /// Stores the fresh pair a password change returned (#199, server
    /// 1.49.1): the change revoked every token of the account, this device's
    /// too. Bound to the origin that issued it, like every sign-in. A Keychain
    /// failure leaves the old pair, which the 401 bridge then ends.
    public func adoptRotatedSession(_ session: AuthSession) async {
        let issuer = await credentialIssuer()
        do {
            try persist(session, issuedBy: issuer)
        } catch {
            HLLog.auth.error("Password change: new token pair not stored.")
        }
    }

    /// ``adoptRotatedSession(_:)`` as a closure for the store that changes
    /// the password.
    nonisolated var rotatedSessionAdopter: @Sendable (AuthSession) async -> Void {
        { [self] session in await adoptRotatedSession(session) }
    }

    /// Whether a rotation's refresh expiry did not move past the one it
    /// replaced (Befund 7). Whole seconds: the wire carries milliseconds, the
    /// stored ISO string does not.
    nonisolated static func expiryStalled(previous: String?, next: Date) -> Bool {
        guard let previous, let before = ISO8601DateFormatter().date(from: previous) else { return false }
        return next.timeIntervalSince(before) < 1
    }

    /// Befund 7: the instant the session ends for good, when that is less
    /// than ``sessionEndNoticeLead`` away and the server has stopped moving
    /// it (``KeychainKey/refreshTokenExpiryStalled`` matches the stored
    /// expiry). `nil` otherwise, which is every server before 1.50.
    nonisolated static func sessionEndingSoon(keychain: KeychainStoring, now: Date = .now) -> Date? {
        guard let stored = keychain.getString(forKey: KeychainKey.refreshTokenExpiresAt),
              keychain.getString(forKey: KeychainKey.refreshTokenExpiryStalled) == stored,
              let end = ISO8601DateFormatter().date(from: stored),
              end > now,
              end.timeIntervalSince(now) <= sessionEndNoticeLead else { return nil }
        return end
    }

    /// How long before the end the notice shows: fourteen days (#307).
    nonisolated static let sessionEndNoticeLead: TimeInterval = 14 * 24 * 60 * 60

    /// Best-available, non-empty identity label for the cold-launch avatar
    /// seed: `displayName` → `username` → email-local-part (the part before
    /// `@`). Returns `nil` when the user carries no usable label so the
    /// caller skips the Keychain write rather than persisting an empty hint.
    static func identityHint(for user: User) -> String? {
        if let displayName = user.displayName?.trimmedNonEmptyHint {
            return displayName
        }
        if let username = user.username?.trimmedNonEmptyHint {
            return username
        }
        if let email = user.email?.trimmedNonEmptyHint {
            let local = email.split(separator: "@", maxSplits: 1).first.map(String.init) ?? email
            return local.trimmedNonEmptyHint
        }
        return nil
    }
}

// MARK: - Atomic credential teardown

extension AuthService {
    /// Advances the refresh-persistence boundary and wipes every account-bound
    /// credential in one non-suspending actor turn. A refresh queued during the
    /// synchronous Keychain work cannot enter the actor until its token is gone;
    /// a refresh already suspended carries the previous generation and is
    /// discarded on resume.
    func invalidateAndWipeDeletedAccountCredentials() {
        credentialPersistenceGeneration &+= 1
        Self.wipeDeletedAccountKeychain(using: keychain)
    }

    /// Terminal session teardown used by explicit logout and the unauthorized
    /// bridge. Generation invalidation and every auth-bundle removal are one
    /// synchronous actor turn, so a queued refresh cannot observe the advanced
    /// generation while the old refresh token is still present.
    ///
    /// Every key is attempted. Explicit logout still receives the first removal
    /// error after the complete best-effort wipe; terminal unauthorized handling
    /// intentionally ignores it, matching its previous fail-closed behavior.
    func invalidateAndWipeSessionCredentials() throws -> String? {
        let previousUserID = keychain.getString(forKey: KeychainKey.userID)
        if let previousUserID { try? keychain.setString(previousUserID, forKey: KeychainKey.lastSessionUserID) } // A2
        credentialPersistenceGeneration &+= 1
        let requiredKeys = [
            KeychainKey.authToken,
            KeychainKey.refreshToken,
            KeychainKey.refreshTokenExpiresAt,
            KeychainKey.refreshTokenExpiryStalled,
            KeychainKey.accessTokenExpiresAt,
            KeychainKey.credentialHostFingerprint,
            KeychainKey.userID
        ]
        var firstError: (any Error)?
        for key in requiredKeys {
            do {
                try keychain.remove(forKey: key)
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        // The display-name hint has always been best-effort on explicit logout.
        // Preserve that contract while still attempting it in the same actor turn.
        try? keychain.remove(forKey: KeychainKey.userDisplayName)
        if let firstError { throw firstError }
        return previousUserID
    }
}

// MARK: - Web-handoff login (#65 / v1.32.11)

/// Same-file extension (NOT a separate file): `webLoginTokenExchange` reads the
/// fileprivate `NativeLoginResponse` DTO and the actor-private `persist(_:)`,
/// both of which a same-file extension can still see. Keeping it out of the
/// actor's primary body holds AuthService under the SwiftLint `type_body_length`
/// error (actor body ≤ 500 lines).
public extension AuthService {
    /// #65 / v1.32.11 — exchanges a native web-handoff one-time login code (from
    /// the `healthlog://login-callback?code=hlh_…` redirect) for the STANDARD
    /// native token bundle at `POST /api/auth/native/token`. Structurally
    /// identical to ``oidcNativeTokenExchange(code:codeVerifier:)`` — only the
    /// path differs: the body carries the opaque `code` + the app's in-memory
    /// PKCE `codeVerifier`, and it pins `X-Client-Type: native` explicitly. The
    /// `data` is the SAME `AccessRefreshBundle` password / passkey / OIDC login
    /// issues, so it decodes through the existing ``NativeLoginResponse`` DTO
    /// unchanged → persists via the SAME Keychain path and returns the session.
    /// Web-login and OIDC codes are separate server-side; this route only
    /// honours web-login codes.
    ///
    /// **Exchange exactly once.** `maxRetries: 0` keeps this to a single network
    /// call — a replayed/consumed code revokes the freshly-issued pair
    /// server-side (interception containment), so any failure (single generic
    /// 401 for every invalid-code class) is a login failure the caller surfaces,
    /// never a retry. `failFast: true` matches the other interactive auth legs.
    /// The `code` + `codeVerifier` + tokens are sensitive — never logged.
    func webLoginTokenExchange(code: String, codeVerifier: String) async throws -> AuthSession {
        struct Body: Encodable {
            let code: String
            let codeVerifier: String
        }
        let bodyData = try JSONEncoder.hlDefault.encode(Body(code: code, codeVerifier: codeVerifier))
        let req = APIRequest<NativeLoginResponse>(
            method: .post,
            path: "/api/auth/native/token",
            body: bodyData,
            extraHeaders: ["X-Client-Type": "native"],
            maxRetries: 0,
            failFast: true
        )
        let issuer = await credentialIssuer()
        let response = try await api.send(req)
        let session = try response.asAuthSession()
        try persist(session, issuedBy: issuer)
        return session
    }

    /// #65 / **13-02** — fail-closed gate: may this server's web-handoff login
    /// be offered to the user?
    ///
    /// **This used to be a version statement, and a version is not a
    /// reachability statement.** `GET /api/version` → `isAtLeast("1.32.11")`
    /// answers "were these routes ever built here", which is necessary and not
    /// sufficient. The operator's instance is far past the floor and its login
    /// route still `307`s to `https://0.0.0.0:3000/…` — a redirect built from
    /// the process bind address instead of the forwarded host
    /// (healthlog-iOS#96, measured). Build 266 therefore showed a brand-new
    /// user a CTA into a browser error page and called it available.
    ///
    /// So the floor is now the *first* of two questions, and the second one
    /// asks the login route itself where it leads. Any failure at either step —
    /// offline, decode error, pre-contract build, missing route, dead-end
    /// redirect — keeps the native password form. Probed off `OnboardingFlow`
    /// alongside `registrationEnabled` + `oidcStatus`.
    func webLoginAvailable() async -> Bool {
        await webLoginRouteStatus().isAvailable
    }

    /// The gate's reasoning, not just its verdict. Callers that
    /// only need yes/no use ``webLoginAvailable()``; this exists so a failure
    /// can be *named* in a log line and in a summary rather than collapsing
    /// into a silent `false`.
    ///
    /// Cached per host for the lifetime of this service, because the auth step
    /// probes on step transitions and must never probe per render. The cache
    /// key is the host the probe was made against, so re-targeting the app at
    /// a different server re-asks rather than reusing a verdict about somebody
    /// else's instance.
    func webLoginRouteStatus() async -> WebLoginRouteStatus {
        let host = AppEnvironment.currentBaseURL(keychain: keychain)?.host?.lowercased()
        if let cached = cachedWebLoginRouteStatus, cached.host == host {
            return cached.status
        }
        let status = await resolveWebLoginRouteStatus()
        cachedWebLoginRouteStatus = (host: host, status: status)
        // Closed-set word, no host, no token — operator-grade.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.auth.debug("Web-login route probe: \(status.logLabel, privacy: .public)")
        return status
    }

    private func resolveWebLoginRouteStatus() async -> WebLoginRouteStatus {
        guard let info = try? await api.fetchServerVersion() else { return .unreachable }
        guard WebHandoffLogin.isAvailable(on: info) else { return .versionTooOld }
        // A throwaway challenge: the probe's state cookie is discarded with the
        // response, and the real flow mints its own inside the browser session.
        return await api.probeWebLoginRoute(codeChallenge: OidcPKCE.generate().codeChallenge)
    }
}
