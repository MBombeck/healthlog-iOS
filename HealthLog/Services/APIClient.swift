import Foundation
import Synchronization

public struct SharingRecoveryEvent: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case accessDenied
        case sessionChanged
    }

    public let reason: Reason
    public let reconciledUser: User?
}

/// Synchronous, lock-backed callback slot so the composition root can install
/// the security-sensitive sharing-recovery bridge before `AppContainer.init`
/// returns. A fire-and-forget actor hop here would leave a launch-time window
/// in which the first selected-record refusal could arrive before the handler.
private final class SharingRecoveryHandlerSlot: @unchecked Sendable {
    typealias Handler = @Sendable (SharingRecoveryEvent) async -> Void

    private let lock = NSLock()
    private var handler: Handler?

    func set(_ handler: @escaping Handler) {
        lock.withLock { self.handler = handler }
    }

    func invoke(_ event: SharingRecoveryEvent) async {
        let handler: Handler? = lock.withLock { self.handler }
        await handler?(event)
    }
}

// The transport actor predates the repository's current split budgets and is
// deliberately kept in one file while auth, retry, pinning, and stream behavior
// remain one state machine. New logic still receives scoped complexity checks.
// swiftlint:disable file_length type_body_length

/// `WebLoginRouteProbing` is inherited rather than restated so the
/// availability gate can ask any client where the login route leads, while the
/// 67 stub conformers inherit the fail-closed default (see
/// `WebLoginRouteProbe.swift`) instead of each implementing a transport they do
/// not own.
public protocol APIClientProtocol: Sendable, WebLoginRouteProbing {
    func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T
    func sendVoid(_ request: APIRequest<EmptyPayload>) async throws
    func download(_ request: APIRequest<Data>) async throws -> (Data, HTTPURLResponse)
    /// Progressive SSE line stream for the coach turn.
    /// Returns the response body as a sequence of newline-delimited lines that
    /// arrive AS THEY STREAM (not buffered whole), so the caller can parse + render
    /// each `token` frame the instant it lands instead of waiting for the body to
    /// close. Rides the same pinned streaming session as ``download(_:)`` (idle-reset
    /// request timeout + generous resource ceiling), so the inactivity timeout /
    /// cancellation contract is identical — only the body delivery is incremental.
    /// Throws the same mapped ``HLError`` cases as ``download(_:)`` (incl. the 429
    /// rate-limit + the typed assistant-disabled / module-disabled error body)
    /// before the first line; a mid-stream socket failure surfaces as a thrown
    /// error from the returned sequence.
    ///
    /// A default extension implementation buffers via ``download(_:)`` and replays
    /// the lines (so test stubs need not synthesize a live byte stream); the
    /// production ``APIClient`` overrides it with a true `URLSession.bytes(for:)`
    /// stream.
    func streamLines(_ request: APIRequest<Data>) async throws -> AsyncThrowingStream<String, Error>

    /// **Data-Privacy audit H1** — purge any on-disk / in-memory `URLCache` PHI
    /// residue (dashboard / measurements / medications / labs JSON) held by the
    /// client's sessions. Called from the logout / account-deletion cascade so
    /// no cached response body outlives the signed-in user. A default no-op is
    /// provided (below) so test stubs — which own no real `URLSession` — need
    /// not implement it.
    func purgeCachedResponses() async

    /// Ends the reads several callers share (``SharedReadFlights``). They
    /// belong to no caller, so none of the cancelled ones ends them; only the
    /// end of the account does. A no-op for a client that shares none.
    func cancelSharedReads() async

    /// Send an app-owned file as the whole request
    /// body, in exactly one authenticated attempt.
    ///
    /// This is the only route in the client that never materialises its body.
    /// It is deliberately narrower than ``send(_:)`` rather than a flag on it,
    /// because three of that method's behaviours are wrong for a body this
    /// size and each of them is wrong silently:
    ///
    /// * **No transport retry.** A 5xx or a dropped socket re-sends the whole
    ///   archive. The user re-taps instead; the server's content-hash dedup
    ///   makes an explicit retry resolve to the same job.
    /// * **No authentication recovery.** The 401 → refresh → replay bridge
    ///   would replay the body too. A 401 surfaces.
    /// * **No redirect following.** Foundation replays a body across a
    ///   redirect; see `APIClient+FileUpload.swift`.
    ///
    /// Route, headers, pinning, status handling, envelope decoding and
    /// `URLError` mapping all still come from this client — only the body's
    /// delivery differs.
    ///
    /// The default implementation **throws**. It is not a buffering fallback on
    /// purpose: a stub that quietly read the file into memory would satisfy
    /// every caller while destroying the one property this method exists for,
    /// and it would do so in exactly the test that was supposed to prove the
    /// property held.
    func uploadFile<T: Decodable & Sendable>(_ request: APIFileUploadRequest<T>) async throws -> T
}

public extension APIClientProtocol {
    /// #37 / v1.23.0 — surfaces the decoded server envelope's `data` **and**
    /// `meta` to the caller WITHOUT throwing when `data == nil`. The generic
    /// ``send(_:)`` discards `meta` entirely and treats a `data == null` body
    /// as a fall-through to a raw `T` decode — which is exactly the bug that
    /// hard-blocked MFA-enrolled users (the `MfaRequiredResponse` carries
    /// `data: null` + `meta.mfaRequired`, so `send` never saw the challenge).
    ///
    /// This routes through ``download(_:)`` (which runs the same status-code /
    /// typed-error handling as ``send(_:)`` via the concrete client's
    /// `ensureSuccess`), then decodes the envelope locally so both `data` and
    /// `meta` are returned. A non-nil `error` still throws (a genuine server
    /// rejection). Used by the email/password login branch + the webauthn-2FA
    /// options leg. Implemented as a protocol extension (not a requirement) so
    /// no existing conformer needs to change — it rides the existing
    /// ``download(_:)`` requirement.
    func sendEnvelope<T: Decodable & Sendable>(
        _ request: APIRequest<T>
    ) async throws -> (data: T?, meta: APIEnvelopeMeta?) {
        // Re-project the typed request onto an `APIRequest<Data>` carrying the
        // identical wire fields (incl. `failFast` / `maxRetries` / idempotency
        // key) so `download` issues the byte-for-byte same call.
        let dataRequest = APIRequest<Data>(
            method: request.method,
            path: request.path,
            query: request.query,
            body: request.body,
            extraHeaders: request.extraHeaders,
            idempotencyKey: request.idempotencyKey,
            maxRetries: request.maxRetries,
            failFast: request.failFast,
            streaming: request.streaming,
            allowsAuthenticationRecovery: request.allowsAuthenticationRecovery
        )
        let (data, response) = try await download(dataRequest)
        guard let envelope = try? JSONDecoder.hlDefault.decode(APIEnvelope<T>.self, from: data) else {
            // Preserve the raw-`T` fallback that `send`/`decodePayload` keep:
            // a non-enveloped 200 (a future caller, or an upstream proxy that
            // strips the envelope) still decodes into `(data: T, meta: nil)` rather
            // than failing the whole call. The login/MFA callers always envelope,
            // so this only widens tolerance — it never changes their behaviour.
            if let raw = try? JSONDecoder.hlDefault.decode(T.self, from: data) {
                return (raw, nil)
            }
            throw HLError.decoding("sendEnvelope: could not decode envelope for \(request.path)")
        }
        if let err = envelope.error {
            throw HLError.server(status: response.statusCode, code: envelope.meta?.errorCode ?? envelope.errorCode, message: err)
        }
        return (envelope.data, envelope.meta)
    }

    /// Default progressive-stream shim: buffer the body via ``download(_:)`` and
    /// replay it line-by-line. Not actually incremental (the whole body lands
    /// before the first line is yielded), but it gives every conformer — including
    /// the canned-SSE test stubs — a working `streamLines` without a live socket.
    /// The production ``APIClient`` overrides this with a real
    /// `URLSession.bytes(for:)` stream that IS incremental.
    /// Default no-op for the URLCache PHI purge (audit H1). The production
    /// ``APIClient`` overrides this to clear its three sessions' caches plus
    /// `URLCache.shared`; stub conformers hold no real `URLSession`, so there
    /// is nothing to purge.
    func purgeCachedResponses() async {}

    func cancelSharedReads() async {}

    /// See the requirement's documentation for why this throws instead of
    /// reading the file. A conformer that needs the behaviour implements it;
    /// one that does not, fails loudly the first time somebody routes a
    /// file-backed body through it.
    func uploadFile<T: Decodable & Sendable>(_ request: APIFileUploadRequest<T>) async throws -> T {
        throw HLError.unknown(
            "uploadFile(_:) is not implemented by \(Self.self); a file-backed body has no in-memory fallback by design"
        )
    }

    func streamLines(_ request: APIRequest<Data>) async throws -> AsyncThrowingStream<String, Error> {
        let (data, _) = try await download(request)
        // BH-final-diff H5 — preserve blank lines (event terminators). The
        // production `URLSession.AsyncBytes.lines` emits an empty string for a
        // blank line; the SSE reassembler relies on those terminators to delimit
        // events whose payload spans multiple `data:` lines. Dropping empties here
        // would merge every event into one payload at end-of-stream, so keep them.
        let lines = (String(data: data, encoding: .utf8) ?? "")
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        return AsyncThrowingStream { continuation in
            for line in lines {
                continuation.yield(line)
            }
            continuation.finish()
        }
    }
}

/// Server 1.49.0 (#191): a single-entry route that carries an `externalId`
/// answers `410` with `meta.reason == "deleted_in_healthlog"` when the person
/// deleted that entry in HealthLog (`POST /api/mood-entries`, the named
/// sleep-stage body of `POST /api/measurements`, `POST /api/cycle/day-logs`
/// from Apple Health, `POST /api/anamnesis/audit-c`). Nothing is written and
/// every repeat gets the same answer, so it is final and nobody's failure:
/// the bulk routes say the same with `skipped` + `deleted_in_healthlog`.
extension HLError {
    static let deletedInHealthLogReason = "deleted_in_healthlog"

    /// `true` for that answer. The reason travels in the error's `code`
    /// (``refusalCode(_:_:fallback:)``), because `HLError.server` has no
    /// `meta`.
    var isDeletedInHealthLog: Bool {
        guard case let .server(status, code?, _) = self, status == 410 else { return false }
        return code == Self.deletedInHealthLogReason || code.hasSuffix("." + Self.deletedInHealthLogReason)
    }

    /// Server 1.51.0 (#218): `410` `measurement.excluded`, `reason:
    /// "excluded"`. The person keeps this metric (or this date range of it)
    /// out of the source's sync; final in the same way.
    static let excludedFromSyncReason = "excluded"

    var isExcludedFromSync: Bool {
        guard case let .server(status, code?, _) = self, status == 410 else { return false }
        return code == Self.excludedFromSyncReason || code.hasSuffix("." + Self.excludedFromSyncReason)
    }

    /// A `410` that settles the entry for good: deleted in HealthLog or kept
    /// out of the sync.
    var isFinalSyncRefusal: Bool {
        isDeletedInHealthLog || isExcludedFromSync
    }

    /// The code a refusal is thrown with. Unchanged, except for a `410` whose
    /// `meta.reason` says the entry was deleted in HealthLog while its
    /// `errorCode` does not end in that reason (or is missing): then the reason
    /// stands in, so ``isDeletedInHealthLog`` follows the reason, as the server
    /// asks, and not the spelling of one route's code.
    static func refusalCode(_ status: Int, _ meta: APIEnvelopeMeta?, fallback: String?) -> String? {
        let code = meta?.errorCode ?? fallback
        guard status == 410, let reason = meta?.reason,
              reason == deletedInHealthLogReason || reason == excludedFromSyncReason else { return code }
        if let code, code == reason || code.hasSuffix("." + reason) { return code }
        return reason
    }
}

/// At most two bulk uploads on the wire at once (server 1.49.0, contract part
/// 1, 2.9).
///
/// The server runs two uploads per credential and lets four more wait up to
/// five seconds; beyond that it answers `429`. A first Apple Health sync had
/// four in flight (importers, outbox replay, statistics sweep, dose import),
/// each bounded on its own and none aware of the others. The gate sits in the
/// transport because that is the one place all of them pass.
///
/// Per client and per process: a widget or an intent posting a dose from its
/// own process is not counted here. The server's line absorbs that one.
final class BulkUploadGate: Sendable {
    /// The nine routes the server admits through its upload gate.
    static let paths: Set<String> = [
        "/api/measurements/batch",
        "/api/insights/ecg",
        "/api/workouts/batch",
        "/api/symptoms/events/batch",
        "/api/nutrients/batch",
        "/api/mood-entries/bulk",
        "/api/cycle/day-logs/bulk",
        "/api/medications/intake/bulk",
        "/api/labs/fhir-batch"
    ]

    static func covers(method: HTTPMethod, path: String) -> Bool {
        method == .post && paths.contains(path)
    }

    private struct State {
        var free: Int
        var nextID: UInt64 = 0
        var waiters: [(id: UInt64, continuation: CheckedContinuation<Void, Error>)] = []
        /// Waiters cancelled before their continuation was parked.
        var cancelled: Set<UInt64> = []
    }

    private let state: Mutex<State>

    init(limit: Int = 2) {
        state = Mutex(State(free: max(1, limit)))
    }

    /// Takes a place, waiting in arrival order when both are taken. Throws
    /// `CancellationError` when the task is cancelled before it got one.
    func acquire() async throws {
        try Task.checkCancellation()
        let waiterID: UInt64? = state.withLock { state in
            if state.free > 0 {
                state.free -= 1
                return nil
            }
            state.nextID += 1
            return state.nextID
        }
        guard let waiterID else { return }
        defer { state.withLock { _ = $0.cancelled.remove(waiterID) } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let answer: Result<Void, Error>? = state.withLock { state in
                    if state.cancelled.remove(waiterID) != nil { return .failure(CancellationError()) }
                    // A place may have come free since the id was drawn.
                    if state.free > 0 {
                        state.free -= 1
                        return .success(())
                    }
                    state.waiters.append((waiterID, continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) }
            }
        } onCancel: {
            let parked: CheckedContinuation<Void, Error>? = state.withLock { state in
                if let index = state.waiters.firstIndex(where: { $0.id == waiterID }) {
                    return state.waiters.remove(at: index).continuation
                }
                state.cancelled.insert(waiterID)
                return nil
            }
            parked?.resume(throwing: CancellationError())
        }
    }

    /// Gives the place to the longest waiter, or back to the pool.
    func release() {
        let next: CheckedContinuation<Void, Error>? = state.withLock { state in
            guard !state.waiters.isEmpty else {
                state.free += 1
                return nil
            }
            return state.waiters.removeFirst().continuation
        }
        next?.resume()
    }

    /// For tests: how many are waiting for a place.
    var waitingCount: Int {
        state.withLock { $0.waiters.count }
    }
}

public actor APIClient: APIClientProtocol {
    /// Shared by every request of this client (`BulkUploadGate`).
    nonisolated let bulkGate = BulkUploadGate()
    public private(set) var environment: AppEnvironment
    public let keychain: KeychainStoring
    public let pinner: CertificatePinner
    /// `internal` (not `private`) so `APIClient+HealthProbe.swift` can run
    /// the captive-portal probe through the same pinned session.
    let session: URLSession
    /// Dedicated FAIL-FAST session for interactive auth legs (passkey
    /// login-options/verify, email login, register, refresh). The default
    /// `session` waits for connectivity + a 60 s resource timeout — right for
    /// the outbox, wrong for the login door (a no-network attempt parks on a
    /// dead spinner). This flips `waitsForConnectivity = false` (→ immediate
    /// `HLError.offline`) + a short request timeout, rides the SAME pin
    /// contract, and inherits the caller's `protocolClasses` (so `MockURLProtocol`
    /// still intercepts). Selected per-request via `APIRequest.failFast`; every
    /// non-auth request keeps the patient `session` untouched.
    let authSession: URLSession
    /// Dedicated STREAMING session for the server-Coach SSE turn
    /// (`POST /api/insights/chat`). Applies ``CoachStreamTimeoutPolicy`` (idle-reset
    /// request timeout + generous resource ceiling) instead of the patient
    /// session's 20 s/60 s wall, which prematurely cut off a slow LLM turn. Same
    /// pin contract + headers + protocol classes as the patient session.
    let streamingSession: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder
    /// Internal for `APIClient+CredentialHost.swift`, which ends a session
    /// whose credentials were refused for the configured origin.
    ///
    /// Waited for, so it only decides and starts the sign-out: the sign-out
    /// waits for the loads that send these very requests
    /// (`UnauthorizedHandlerRef`).
    let onUnauthorized: (@Sendable () async -> Void)?
    /// Notification closure invoked when a route refuses an
    /// AI action (``AIRefusal``). AppContainer wires this to mirror the refusal
    /// into ``AICapabilityGate`` so the surface follows on the next render tick,
    /// without waiting for the next `/api/auth/me` load. Fire-and-forget: the
    /// thrown ``HLError/aiUnavailable(_:)`` is the authoritative signal.
    private var onAIRefusal: (@Sendable (AIRefusal) async -> Void)?
    /// #30 / v1.18.0 — fire-and-forget mirror invoked when a route 403's with
    /// `meta.errorCode: "module.disabled"` + `meta.module: "<key>"`. AppContainer
    /// wires this to flip the matching key OFF in ``ModuleGate`` so the surface
    /// disappears on the same tick the route rejects, without waiting on the
    /// next `/api/auth/me` refresh. The closure runs fire-and-forget (the
    /// surfaced `HLError.moduleDisabled(_:)` is the authoritative signal; the
    /// gate mirror is a convenience). The argument is the `meta.module` key.
    var onModuleDisabled: (@Sendable (String) async -> Void)?
    /// #240: the module map every request is checked against before it
    /// goes out (`APIClient+ModuleRoutes.swift`).
    nonisolated let moduleRoutes: ModuleRouteGate
    /// Server 1.50 — the second-factor hold (`APIClient+MfaEnrollmentHold.swift`).
    var mfaEnrollmentHold = MfaEnrollmentHoldState()
    /// #301: compressed batch bodies (`BatchBodyGzip.swift`).
    var batchGzip = BatchBodyGzip.HostState()
    /// Optional refresh-attempt closure (siehe `05-auth-flows.md §3.1`). Wenn
    /// gesetzt, versucht APIClient bei jedem 401 genau **einen** Refresh und
    /// gated `onUnauthorized` am dreiwertigen ``RefreshOutcome``:
    /// `.refreshed` → Original-Request mit frischem Bearer wiederholen,
    /// `.authFailure` → `onUnauthorized` (Logout-Cascade),
    /// `.transient` → **kein** Logout (Session überlebt, der Request schlägt
    /// dieses eine Mal fehl). Letzteres ist die 401-Cascade-Schutzschicht:
    /// ein transienter Refresh-Fehler darf nicht in einen Logout-Storm kippen.
    private var refreshHandler: (@Sendable () async -> RefreshOutcome)?
    private var selectedAccount: AccountAccessEntry?
    /// D5 #2: the shared `/api/auth/me` answer (`APIClient+AuthMeSnapshot.swift`).
    var authMeSnapshot = AuthMeSnapshot()
    /// #204: identical reads on the wire at once share one request.
    var sharedReadFlights = SharedReadFlights()
    private nonisolated let sharingRecoveryHandler = SharingRecoveryHandlerSlot()
    /// Where a failure the server answered is recorded with its
    /// request id. Production writes to the process-wide log the error banner
    /// and "Support-Info kopieren" read; a test injects its own.
    nonisolated let failureLog: RecentFailureLog
    /// T1 (1.4), test seam: the clock `execute` reads a rate-limit reset
    /// against and sleeps its retry delays on. Production is `.live`.
    private let retryClock: APIRetryClock
    private let timing: APITransportTiming

    public init(
        environment: AppEnvironment,
        keychain: KeychainStoring,
        pinner: CertificatePinner = CertificatePinner(),
        sessionConfiguration: URLSessionConfiguration = .default,
        // The timeout policy for the coach SSE streaming session.
        // Production uses the generous default (`.coachStream`); a test can inject
        // a short policy to exercise the inactivity-stall path without a real
        // 120 s wait. Non-streaming paths are unaffected by this value.
        coachStreamPolicy: CoachStreamTimeoutPolicy = .coachStream,
        onUnauthorized: (@Sendable () async -> Void)? = nil,
        refreshHandler: (@Sendable () async -> RefreshOutcome)? = nil,
        failureLog: RecentFailureLog = .shared,
        retryClock: APIRetryClock = .live,
        moduleRoutes: ModuleRouteGate = ModuleRouteGate()
    ) {
        self.init(
            environment: environment,
            keychain: keychain,
            pinner: pinner,
            sessionConfiguration: sessionConfiguration,
            coachStreamPolicy: coachStreamPolicy,
            onUnauthorized: onUnauthorized,
            refreshHandler: refreshHandler,
            failureLog: failureLog,
            retryClock: retryClock,
            moduleRoutes: moduleRoutes,
            timing: .live
        )
    }

    /// The designated form; `timing` is a test seam (``APITransportTiming``).
    init(
        environment: AppEnvironment,
        keychain: KeychainStoring,
        pinner: CertificatePinner = CertificatePinner(),
        sessionConfiguration: URLSessionConfiguration = .default,
        coachStreamPolicy: CoachStreamTimeoutPolicy = .coachStream,
        onUnauthorized: (@Sendable () async -> Void)? = nil,
        refreshHandler: (@Sendable () async -> RefreshOutcome)? = nil,
        failureLog: RecentFailureLog = .shared,
        retryClock: APIRetryClock = .live,
        moduleRoutes: ModuleRouteGate = ModuleRouteGate(),
        timing: APITransportTiming
    ) {
        self.timing = timing
        self.moduleRoutes = moduleRoutes
        self.failureLog = failureLog
        self.retryClock = retryClock
        self.environment = environment
        self.keychain = keychain
        self.pinner = pinner
        self.onUnauthorized = onUnauthorized
        self.refreshHandler = refreshHandler

        // No request reaches the network while the demonstration runs.
        let config = DemoMode.guarded(sessionConfiguration)
        Self.disableCookies(config)
        config.timeoutIntervalForRequest = timing.request
        config.timeoutIntervalForResource = timing.resource
        config.waitsForConnectivity = true
        config.httpAdditionalHeaders = [
            "User-Agent": "HealthLog-iOS/\(environment.appVersion) (\(environment.bundleID))",
            "X-Client-Type": "native" // Signal: Login soll Bearer-Token zurückgeben.
        ]

        let delegate = PinningDelegate(pinner: pinner)
        session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        // Fail-fast auth session: same pinning/headers/protocol-classes,
        // but never waits for connectivity + short timeout. Built from a fresh
        // sibling config (inheriting `protocolClasses` so `MockURLProtocol`
        // still intercepts) so these knobs can't leak into the outbox config.
        let authConfig = URLSessionConfiguration.default
        authConfig.protocolClasses = config.protocolClasses
        Self.disableCookies(authConfig)
        authConfig.httpAdditionalHeaders = config.httpAdditionalHeaders
        authConfig.waitsForConnectivity = false
        authConfig.timeoutIntervalForRequest = 15
        authConfig.timeoutIntervalForResource = 20
        let authDelegate = PinningDelegate(pinner: pinner)
        authSession = URLSession(configuration: authConfig, delegate: authDelegate, delegateQueue: nil)

        // Streaming session for the server-Coach SSE turn. Same
        // pin/headers/protocol-classes as the patient session, but timeouts come
        // from `coachStreamPolicy`: request = inactivity timeout (resets on every
        // received chunk, so an actively streaming reply never trips it), resource
        // = generous overall ceiling (a long-but-valid stream isn't cut at 60 s).
        // `waitsForConnectivity = false` so a no-network coach turn fails fast.
        let streamingConfig = URLSessionConfiguration.default
        streamingConfig.protocolClasses = config.protocolClasses
        Self.disableCookies(streamingConfig)
        streamingConfig.httpAdditionalHeaders = config.httpAdditionalHeaders
        streamingConfig.timeoutIntervalForRequest = coachStreamPolicy.inactivityTimeout
        streamingConfig.timeoutIntervalForResource = coachStreamPolicy.overallCeiling
        streamingConfig.waitsForConnectivity = false
        let streamingDelegate = PinningDelegate(pinner: pinner)
        streamingSession = URLSession(configuration: streamingConfig, delegate: streamingDelegate, delegateQueue: nil)

        // Single source of truth: `JSONDecoder.hlDefault` — siehe
        // `Util/JSONDecoder+HLDefault.swift`. Akzeptiert ISO8601 (fractional +
        // plain) plus YYYY-MM-DD Day-Keys. camelCase belassen.
        decoder = .hlDefault

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
    }

    /// **No cookies, ever (Befund 1, BUGHUNT-2-AUTH).** The server answers
    /// three routes the app calls natively (change password, registration,
    /// passkey sign-in) with a web session cookie, and it reads a cookie
    /// before the bearer. `URLSessionConfiguration.default` keeps that cookie
    /// in `HTTPCookieStorage.shared` and sends it on every later request to the
    /// host, through sign-out and into the next account's sign-in. The bearer
    /// is the only credential this client sends, so every session it builds
    /// has no cookie store, sets no cookie and accepts none.
    nonisolated static func disableCookies(_ config: URLSessionConfiguration) {
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
    }

    /// Removes every cookie an earlier build let into `storage` (Befund 1).
    /// The update path: an installation from before ``disableCookies(_:)``
    /// may still hold the server's session cookie in `Library/Cookies`, which
    /// outlives a sign-out and is not bound to the device the way the Keychain
    /// is. The app sends no cookie of its own anywhere (the web flows run in
    /// `ASWebAuthenticationSession`, whose jar is Safari's), so the whole jar
    /// of the process goes. Run at launch and in every sign-out cascade.
    nonisolated static func purgeStoredCookies(in storage: HTTPCookieStorage = .shared) {
        guard let cookies = storage.cookies, !cookies.isEmpty else { return }
        for cookie in cookies {
            storage.deleteCookie(cookie)
        }
        HLLog.security.notice("Removed the stored cookies of an earlier build.")
    }

    // MARK: - Public API

    public func send<T: Decodable & Sendable>(_ request: APIRequest<T>) async throws -> T {
        let started = ContinuousClock.now
        do {
            let (data, response) = try await executeSharingAuthMe(request)
            return try await readAnswer(to: request, data: data, response: response)
        } catch {
            EndpointFailureDiagnostics.record(error, method: request.method, path: request.path, since: started)
            throw error
        }
    }

    /// Runs the status check and decode of one response and, if they
    /// throw, records the failure with the request id of exactly that
    /// response before rethrowing. `internal` so the file upload path uses it.
    func recordingFailure<R>(
        method: HTTPMethod,
        path: String,
        response: HTTPURLResponse,
        data: Data,
        _ check: () throws -> R
    ) rethrows -> R {
        do {
            return try check()
        } catch {
            failureLog.record(error, method: method, path: path, response: response, body: data)
            throw error
        }
    }

    /// Status check, decode and failure record of one answer, with the decode
    /// off the actor.
    func readAnswer<T: Decodable & Sendable>(
        to request: APIRequest<T>,
        data: Data,
        response: HTTPURLResponse
    ) async throws -> T {
        do {
            try ensureSuccess(response: response, data: data)
            return try await decodeOffActor(T.self, data: data, status: response.statusCode)
        } catch {
            failureLog.record(error, method: request.method, path: request.path, response: response, body: data)
            throw error
        }
    }

    /// ``decodePayload(_:data:status:)`` beside the actor, not on it: every
    /// answer of an opening screen used to be read one after the other, and a
    /// small one waited for the long list in front of it (#204).
    /// `@concurrent` for the reason given at `SWRCoordinator.decodeOffActor`.
    @concurrent
    private nonisolated func decodeOffActor<T: Decodable & Sendable>(
        _ type: T.Type,
        data: Data,
        status: Int
    ) async throws -> T {
        try decodePayload(type, data: data, status: status)
    }

    /// `internal`, not `private`, so `APIClient+FileUpload.swift` decodes the
    /// one-shot upload's response through this exact envelope logic instead of
    /// growing a second one (Swift's `private` is file-scoped).
    nonisolated func decodePayload<T: Decodable & Sendable>(_ type: T.Type, data: Data, status: Int) throws -> T {
        // Server-Envelope ist Pflicht (`{ data, error }`); Fallback nur für Endpoints ohne Envelope.
        if let envelope = try? decoder.decode(APIEnvelope<T>.self, from: data) {
            if let err = envelope.error {
                // Preserve the typed error-code discriminator (was dropped as `nil`
                // here, so generic `send()` callers couldn't distinguish e.g.
                // `documents.inbound.providerUnsupported` from a plain 422). The code
                // lives in `meta.errorCode` (module-gate + document AI shapes); the
                // top-level `errorCode` carries the older assistant-disabled shape.
                throw HLError.server(
                    status: status,
                    code: envelope.meta?.errorCode ?? envelope.errorCode,
                    message: err
                )
            }
            if let payload = envelope.data {
                return payload
            }
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            if data.isEmpty, let empty = EmptyResponse() as? T { return empty } // A bodiless 2xx (204) is the ack.
            throw HLError.decoding(String(describing: error))
        }
    }

    public func sendVoid(_ request: APIRequest<EmptyPayload>) async throws {
        let started = ContinuousClock.now
        do {
            let (data, response) = try await executeSharingAuthMe(request)
            try recordingFailure(method: request.method, path: request.path, response: response, data: data) {
                try ensureSuccess(response: response, data: data)
            }
        } catch {
            EndpointFailureDiagnostics.record(error, method: request.method, path: request.path, since: started)
            throw error
        }
    }

    public func download(_ request: APIRequest<Data>) async throws -> (Data, HTTPURLResponse) {
        let started = ContinuousClock.now
        do {
            let (data, response) = try await executeSharingAuthMe(request)
            try recordingFailure(method: request.method, path: request.path, response: response, data: data) {
                try ensureSuccess(response: response, data: data)
            }
            return (data, response)
        } catch {
            EndpointFailureDiagnostics.record(error, method: request.method, path: request.path, since: started)
            throw error
        }
    }

    /// **Data-Privacy audit H1** — belt-and-braces PHI residue sweep on logout /
    /// account deletion. The three authenticated sessions run on
    /// `URLSessionConfiguration.default`, whose on-disk `URLCache` can persist
    /// cacheable GET response bodies (dashboard summary, measurements,
    /// medications, labs, cycle …) in `Library/Caches/<bundle>/Cache.db` —
    /// surviving both logout AND account deletion, at a weaker file-protection
    /// class than the app's own export discipline. The SWR layer owns the real
    /// caching; this URL cache is pure liability. Purge every session's cache
    /// (patient + fail-fast auth + coach streaming) plus the process-wide
    /// `URLCache.shared` so no PHI JSON outlives the signed-in user. Idempotent
    /// and cheap (logout is rare); called from `performFullLocalLogout`.
    ///
    /// `async`, exactly like the requirement. A synchronous method here
    /// lost to the protocol extension's async no-op whenever a caller wrote
    /// `await client.purgeCachedResponses()` on the concrete actor in an async
    /// context (X1 found it in a test), so that call purged nothing; with the
    /// same signature this method is the witness and always wins.
    public func purgeCachedResponses() async {
        for cache in [
            session.configuration.urlCache,
            authSession.configuration.urlCache,
            streamingSession.configuration.urlCache
        ] {
            cache?.removeAllCachedResponses()
        }
        URLCache.shared.removeAllCachedResponses()
        invalidateAuthMeSnapshot()
        // The recent request ids belong to the closing session.
        failureLog.clear()
    }

    /// Progressive SSE line stream (see protocol doc).
    /// Single-shot (no retry loop): the coach request already carries
    /// `maxRetries: 0`, and a streamed reply must not be silently re-issued mid
    /// way. Resolves the transport exactly like ``execute(_:)`` (streaming session
    /// for the coach turn) and maps the status line up front so a 429 / 5xx / 401 /
    /// 403 throws the same typed ``HLError`` the buffered path would, BEFORE the
    /// caller starts consuming tokens. The returned line stream drives each chunk
    /// as it lands; `URLSession.bytes(for:)` resets the session's inactivity timer
    /// per chunk — identical idle-reset behaviour to ``download(_:)``.
    ///
    /// A 401 is the one answer that is re-sent: it arrives before any line has
    /// reached the caller, so opening the stream again with a renewed bearer
    /// repeats nothing. It goes through the same one-shot bridge as every
    /// other request and only then surfaces as `.unauthorized`.
    public func streamLines(_ request: APIRequest<Data>) async throws -> AsyncThrowingStream<String, Error> {
        if request.method != .get { invalidateAuthMeSnapshot() }
        try refuseBeforeSending(path: request.path, method: request.method, body: request.body)
        var urlRequest = try buildURLRequest(request)
        let transport: URLSession = if request.failFast {
            authSession
        } else if request.streaming {
            streamingSession
        } else {
            session
        }

        var budget = UnauthorizedBudget(userID: keychain.getString(forKey: KeychainKey.userID))
        var opened = try await openStream(urlRequest, on: transport)
        while opened.http.statusCode == 401 {
            guard try await retryAfterUnauthorized(request: request, urlRequest: &urlRequest, budget: &budget) else {
                throw isMfaEnrollmentHeld ? HLError.mfaEnrollmentRequired : HLError.unauthorized
            }
            opened = try await openStream(urlRequest, on: transport)
        }
        let (bytes, http) = opened
        if http.statusCode == 429 {
            let retryAfter = RateLimitDelay.seconds(from: http, body: nil)
            throw HLError.rateLimited(retryAfter: retryAfter)
        }
        // For a non-2xx that carries an error body (e.g. a 403 assistant-disabled
        // envelope), drain the bytes so `ensureSuccess` can decode the typed error
        // — the error body is small, so buffering it is acceptable.
        if !(200 ... 299).contains(http.statusCode) {
            var collected = Data()
            for try await byte in bytes {
                collected.append(byte)
            }
            try recordingFailure(method: request.method, path: request.path, response: http, data: collected) {
                try ensureSuccess(response: http, data: collected)
                throw HLError.server(status: http.statusCode, code: nil, message: "")
            }
        }
        // Adapt the live `AsyncBytes.lines` sequence onto the protocol's
        // `AsyncThrowingStream<String, Error>` so the body is delivered line by
        // line as it streams. Cancelling the consuming task cancels this task,
        // which tears the socket down (cooperative `URLSession` cancellation) —
        // the store's `cancelInFlightTurn()` path, unchanged.
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func openStream(
        _ urlRequest: URLRequest,
        on transport: URLSession
    ) async throws -> (bytes: URLSession.AsyncBytes, http: HTTPURLResponse) {
        do {
            let (bytes, response) = try await transport.bytes(for: urlRequest)
            guard let http = response as? HTTPURLResponse else {
                throw HLError.network(.other("non-HTTP response"))
            }
            return (bytes, http)
        } catch let urlError as URLError {
            throw mapURLError(urlError)
        }
    }

    // MARK: - Internals

    /// Optional Setter — wird vom AppContainer nach Bootstrap genutzt um den
    /// `RefreshCoordinator` einzukoppeln (Composition-Root sieht den Coordinator
    /// erst NACH dem APIClient-Init). Idempotent.
    public func setRefreshHandler(_ handler: @escaping @Sendable () async -> RefreshOutcome) {
        refreshHandler = handler
    }

    /// Composition-root setter for the AI-refusal mirror
    /// closure. Idempotent (overwrites).
    public func setAIRefusalHandler(_ handler: @escaping @Sendable (AIRefusal) async -> Void) {
        onAIRefusal = handler
    }

    /// Composition-root setter for the module-disabled mirror closure.
    /// Idempotent. AppContainer wires this so ``ModuleGate`` learns about a
    /// disabled module in the same tick the route 403's, without a follow-up
    /// `/api/auth/me` round-trip.
    public func setModuleDisabledHandler(_ handler: @escaping @Sendable (String) async -> Void) {
        onModuleDisabled = handler
    }

    /// Installs the narrow Bearer selector used by explicitly admitted record
    /// routes. There is deliberately no UI here; callers may adopt only an
    /// already-decoded, server-resolved entry from `/api/auth/me`.
    public func selectAccount(_ account: AccountAccessEntry?) {
        guard let account else {
            selectedAccount = nil
            return
        }
        guard !account.accountId.isEmpty,
              account.level != .unknown,
              account.recordKind != .unknown,
              account.sections != .unavailable else
        {
            selectedAccount = nil
            return
        }
        selectedAccount = account
    }

    public func selectedAccountID() -> String? {
        selectedAccount?.accountId
    }

    public nonisolated func setSharingRecoveryHandler(
        _ handler: @escaping @Sendable (SharingRecoveryEvent) async -> Void
    ) {
        sharingRecoveryHandler.set(handler)
    }

    /// Live-swap the runtime `AppEnvironment`. Called by `AppContainer.reloadEnvironment`
    /// during onboarding after the user picks a custom server URL — the next request
    /// is built against the new `baseURL` without restarting the app or rebuilding
    /// the URLSession (the session config is bundle-ID + version + UA only; none
    /// of those change when the user just retargets a different host).
    ///
    /// **Runtime guard:** a HOST CHANGE while an auth token is in
    /// the Keychain is refused (logged, the live session continues against the
    /// previous environment): switching mid-session would invalidate the
    /// Cert-Pin SPKI contract of the host the token was issued for. The one
    /// switch-server path (`AppContainer.switchServer(to:)`) wipes the token
    /// first, so the guard never fires on purpose.
    ///
    /// Self-hosted instances run against default server trust; the pin set
    /// only covers hosts the build carries pins for. A refused swap leaves
    /// the container's own `environment` ahead of the client's, which is why
    /// header edits no longer travel this way (they never change the host).
    ///
    /// **Ausnahmen, beide ohne Hostwechsel:** die Ersteinrichtung (R1, keine
    /// bisherige Adresse) und eine unveränderte Adresse (#153: nur die
    /// Zugangs-Header oder die App-Metadaten sind neu). Die zweite hat in 1.4
    /// geänderte Header bis zum nächsten Start verschluckt und in DEBUG eine
    /// `assertionFailure` ausgelöst. Header allein tauscht ``setAccessHeaders(_:)``.
    public func setEnvironment(_ newEnvironment: AppEnvironment) {
        // Ersteinrichtung ist kein Hostwechsel. Ohne bisherige Adresse
        // gibt es keinen vorherigen Host, dessen Pins verletzt werden könnten,
        // und keinen Transport, auf dem der Token je benutzt wurde. Diesen Fall
        // zu verweigern hat den Betreiber ausgesperrt: das Onboarding schrieb
        // die Adresse in den Schlüsselbund, der APIClient behielt `nil`, und
        // jeder Anmeldeversuch warf danach `serverNotConfigured` — beliebig oft.
        let isInitialConfiguration = environment.baseURL == nil
        // Same origin is the same server and the same pins, whatever the
        // spelling or path (the sign-in screen re-confirms an address as typed).
        let isSameAddress = environment.baseURL == newEnvironment.baseURL
            || CredentialHostBinding.origin(of: environment.baseURL)
            == CredentialHostBinding.origin(of: newEnvironment.baseURL)
        if !isInitialConfiguration, !isSameAddress, keychain.getString(forKey: KeychainKey.authToken) != nil {
            HLLog.security.error(
                "setEnvironment refused: auth-token present — environment swap would break Cert-Pin SPKI contract."
            )
            // `_HLAPIClientTestHook.suppressAssertion` lets the unit test exercise
            // the Release branch without aborting the Debug test runner. Production
            // code paths never flip this flag.
            if !_HLAPIClientTestHook.suppressAssertion {
                assertionFailure(
                    "APIClient.setEnvironment called after authentication — would invalidate Cert-Pin SPKI hashes."
                )
            }
            return
        }
        environment = newEnvironment
        batchGzip.isRefused = false
    }

    // Ordered transport state machine: session choice, one-shot auth recovery,
    // rate limits, server retries, URL errors, and typed retry delays.
    // swiftlint:disable:next cyclomatic_complexity
    func execute(_ request: APIRequest<some Any>) async throws -> (Data, HTTPURLResponse) {
        // Server 1.50: nothing goes out that the server refuses until the
        // account has a second factor (`APIClient+MfaEnrollmentHold`), and
        // nothing for a module that is off (#240).
        try refuseBeforeSending(path: request.path, method: request.method, body: request.body)
        var urlRequest = try buildURLRequest(request)
        var attempt = 0
        let maxRetries = request.maxRetries
        // This request's auth-recovery budget: at most one refresh AND at
        // most one retry against a session that rotated underneath it.
        var budget = UnauthorizedBudget(userID: keychain.getString(forKey: KeychainKey.userID))
        var attemptedSharingReconcile = false
        // Interactive auth legs ride the fail-fast session (no
        // wait-for-connectivity, short timeout). The coach SSE
        // turn rides the streaming session (idle-reset request timeout + generous
        // resource ceiling). Everything else keeps the patient outbox session.
        // `failFast` is checked first so an auth leg can never be misrouted onto
        // the streaming budget (the two are mutually exclusive in practice).
        let transport: URLSession = if request.failFast {
            authSession
        } else if request.streaming {
            streamingSession
        } else {
            session
        }

        // Server 1.49.0 admits two bulk uploads per credential; a third waits
        // here instead of in the server's line (`BulkUploadGate`).
        let gatesBulk = BulkUploadGate.covers(method: request.method, path: request.path)

        // Whether any attempt may have reached the server. Once one did, a
        // later attempt without a connection must not call the write unsent.
        var leftTheDevice = false

        while true {
            attempt += 1
            let trace = AttemptTrace(writeGrace: isQueueableWrite(request) && request.body != nil ? timing.writeGrace : nil)
            do {
                let (data, response) = try await bulkGated(gatesBulk) {
                    try await transport.data(for: urlRequest, delegate: trace)
                }
                leftTheDevice = true
                guard let http = response as? HTTPURLResponse else {
                    throw HLError.network(.other("non-HTTP response"))
                }

                if http.statusCode == 401 {
                    // #37/H1 — the TOTP/recovery MFA verify leg must DISTINGUISH a
                    // wrong code (retry) from a dead ticket (eject); the server
                    // returns 401 for BOTH, with only the body message differing.
                    // For this one path surface the 401 body (a typed `.server(401,
                    // …)` via `ensureSuccess` downstream) instead of collapsing to a
                    // bare `.unauthorized`, so `AuthStore.handleMfaVerifyFailure` can
                    // tell them apart. Scoped to exactly this path — every other 401
                    // (incl. login wrong-password + webauthn verify) keeps the
                    // established collapse-to-`.unauthorized` behaviour, and the
                    // refresh→logout bridge is intentionally bypassed here (the ticket,
                    // not a Bearer, is the credential — there is nothing to refresh).
                    if Self.surfaces401(path: request.path, body: data) {
                        return (data, http)
                    }
                    budget.refusalCode = Self.errorCode(in: data)
                    // `urlRequest` still carries the bearer THIS attempt was
                    // sent with, which is what makes the rotation check possible
                    // here; the helper rebuilds it when it says "retry".
                    guard try await retryAfterUnauthorized(
                        request: request,
                        urlRequest: &urlRequest,
                        budget: &budget
                    ) else {
                        // Server 1.50: the refresh was held for a second
                        // factor; the request says so instead of a bare 401.
                        throw isMfaEnrollmentHeld ? HLError.mfaEnrollmentRequired : HLError.unauthorized
                    }
                    attempt = 0
                    continue
                }

                // What an account asked for is not handed to the next one.
                try RequestOwnerBinding.requireSignedIn(budget.userID, for: request.method, in: keychain)

                // #301: an encoding this host cannot read goes out plain.
                if dropsBatchGzip(after: http, data, sent: urlRequest) {
                    urlRequest = try buildURLRequest(request)
                    attempt = 0
                    continue
                }

                // Gated on the only two status codes that can consume the
                // result. This is behaviour-preserving BY CONSTRUCTION, not by
                // argument: both arms below already require `403` and `409`
                // respectively, so for every other status the decode was computed
                // and discarded. It ran on EVERY response — including image
                // bodies from the avatar download, on the actor every request
                // shares.
                //
                // Measured, so the claim is sized honestly rather than inflated:
                // the discarded decode costs ~3 µs on a small JSON body and
                // ~104 µs on a large list body, and only ~0.6 µs on 220 KB of
                // JPEG or PNG (a JSON parser rejects image bytes on the first
                // byte — it does not walk the buffer). So this removes real but
                // small serial work from a shared actor. It is worth doing
                // because it is provably safe, not because it is a cure.
                if http.statusCode == 403 || http.statusCode == 409,
                   let sharingCode = sharingErrorCode(in: data)
                {
                    if http.statusCode == 403,
                       sharingCode == "sharing.access.denied",
                       selectedAccount != nil
                    {
                        await recoverSharingContext(reason: .accessDenied, clearSelection: true)
                        return (data, http)
                    }
                    if http.statusCode == 409,
                       sharingCode == "sharing.session.changed",
                       selectedAccount != nil,
                       !attemptedSharingReconcile
                    {
                        attemptedSharingReconcile = true
                        let selectedID = selectedAccount?.accountId
                        await recoverSharingContext(reason: .sessionChanged, clearSelection: false)
                        guard selectedAccount?.accountId == selectedID else {
                            return (data, http)
                        }
                        urlRequest = try buildURLRequest(request)
                        attempt = 0
                        continue
                    }
                }

                if http.statusCode == 429 {
                    // Ab Server v1.39 trägt jede Limiter-429 `Retry-After`
                    // (Sekunden, ≥ 1) neben `X-RateLimit-Reset` (ISO-8601);
                    // manche Routen spiegeln den Zeitpunkt in `meta.retryAt`.
                    // `RateLimitDelay` liest sie in dieser Reihenfolge (auch die
                    // HTTP-Datumsform) und reicht die Wartezeit im Fehler an den
                    // Aufrufer durch. Der retry-Loop unten wartet genau diesen
                    // Wert ab (kein Backoff-Doppel), aber nur bis zur
                    // In-Request-Obergrenze; länger wartet der Aufrufer selbst
                    // (Outbox-Pause, gehaltener Sweep).
                    let retryAfter = RateLimitDelay.seconds(from: http, body: data, now: retryClock.now())
                    throw HLError.rateLimited(retryAfter: retryAfter)
                }

                // Server v1.40 — a key mismatch does not heal between two
                // attempts; answer at once instead of spinning the backoff.
                if (500 ... 599).contains(http.statusCode), attempt <= maxRetries, !isKeyMismatch(http, data) {
                    try await retryClock.sleep(backoffDelay(attempt: attempt))
                    continue
                }

                return (data, http)
            } catch let urlError as URLError {
                let mapped = mapURLError(urlError, sending: request, trace: trace, sentBefore: leftTheDevice)
                leftTheDevice = leftTheDevice || trace.mayHaveLeftTheDevice
                // The session has already waited for a connection. Asking again
                // three times only keeps the person in front of a spinner.
                let waitedInVain = transport.configuration.waitsForConnectivity && !trace.mayHaveLeftTheDevice
                if mapped.isRetriable, attempt <= maxRetries, !waitedInVain {
                    try await retryClock.sleep(backoffDelay(attempt: attempt))
                    continue
                }
                throw mapped
            } catch let err as HLError {
                if err.isRetriable, attempt <= maxRetries {
                    try await retryClock.sleep(rateLimitOrBackoffDelay(error: err, attempt: attempt))
                    continue
                }
                throw err
            }
        }
    }

    /// One wire attempt inside the bulk gate. The place is held for the
    /// attempt only: a retry wait (a 429's `Retry-After`, a 5xx backoff) runs
    /// outside it, so a waiting request never keeps another one out.
    private func bulkGated<R: Sendable>(
        _ gated: Bool,
        _ attempt: () async throws -> R
    ) async throws -> R {
        guard gated else { return try await attempt() }
        do {
            try await bulkGate.acquire()
        } catch {
            // Cancelled while waiting for a place: the same word a request
            // cancelled on the wire gets.
            throw HLError.canceled
        }
        defer { bulkGate.release() }
        return try await attempt()
    }

    /// Server v1.40 — `503` + `encryption.key_mismatch` (see
    /// ``HLError/isServerKeyMismatch``).
    private func isKeyMismatch(_ http: HTTPURLResponse, _ data: Data) -> Bool {
        http.statusCode == 503 && sharingErrorCode(in: data) == HLError.encryptionKeyMismatchCode
    }

    func sharingErrorCode(in data: Data) -> String? {
        let envelope = try? decoder.decode(APIEnvelope<EmptyPayload>.self, from: data)
        return envelope?.meta?.errorCode ?? envelope?.errorCode
    }

    private func recoverSharingContext(
        reason: SharingRecoveryEvent.Reason,
        clearSelection: Bool
    ) async {
        if clearSelection {
            selectedAccount = nil
        }
        await purgeCachedResponses()
        let request: APIRequest<User> = .get("/api/auth/me")
        let user = try? await send(request)
        await sharingRecoveryHandler.invoke(SharingRecoveryEvent(reason: reason, reconciledUser: user))
    }

    /// What one request may still spend on recovering from a 401: one
    /// refresh (the pre-existing budget) and one retry against a session that
    /// rotated while the request was on the wire. Both are one-shot, so the
    /// pathological case — a server that answers 401 to every bearer — costs at
    /// most three requests and then surfaces as `.unauthorized`.
    private struct UnauthorizedBudget {
        var attemptedRefresh = false
        var retriedAfterRotation = false
        /// The account signed in when the request was first built. A rotated
        /// bearer is re-sent only for the same account (#2): after a sign-out
        /// of A and a sign-in of B the Keychain's bearer is B's.
        let userID: String?
        /// `meta.errorCode` of the 401 being resolved, when its body named
        /// one (Befund 3). The streamed path has no body to read.
        var refusalCode: String?
    }

    /// Resolves a 401 into "re-send" or "give up", and rebuilds
    /// `urlRequest` when it says re-send.
    ///
    /// The defect: at the 24 h access-token boundary every in-flight request
    /// 401s at once, the `RefreshCoordinator` folds them onto ONE rotation
    /// (A → B) and they replay with B. A straggler still on the wire with A
    /// arrives afterwards, gets `401 revoked`, finds no in-flight refresh and
    /// rotates a SECOND time (B → C) — revoking B under the replays that had
    /// just been repaired. Their 401 for B was spent on a refresh they had
    /// already used, so `onUnauthorized` fired and the user was thrown out.
    /// Every morning, without the server ever rejecting a refresh.
    ///
    /// The rule now: a 401 whose bearer is no longer the one in the Keychain is
    /// **not** an auth verdict on this session — it answers a credential that
    /// has since been replaced. Re-send once with the current bearer, without
    /// spending the refresh. Only a 401 for the CURRENT bearer reaches the
    /// refresh bridge, and only that can still log the user out.
    ///
    /// Scope: auth-exempt paths (login et al. — no session to supersede) and
    /// lease-pinned requests (`allowsAuthenticationRecovery == false`, whose
    /// Authorization header is deliberately NOT the Keychain's) are excluded,
    /// exactly as they already are from the refresh bridge.
    private func retryAfterUnauthorized(
        request: APIRequest<some Any>,
        urlRequest: inout URLRequest,
        budget: inout UnauthorizedBudget
    ) async throws -> Bool {
        // #2 — another account signed in while this request was on the wire.
        // Its 401 answers the previous account's bearer; neither a re-send nor
        // a refresh may carry the body over to the account now signed in, and
        // the new session is no reason to sign anyone out.
        guard RequestOwnerBinding.canonical(keychain.getString(forKey: KeychainKey.userID))
            == RequestOwnerBinding.canonical(budget.userID) || Self.isAuthExempt(path: request.path) else
        {
            HLLog.api.info("401 for a session that has since changed accounts — not re-sent")
            return false
        }
        let currentBearer = keychain.getString(forKey: KeychainKey.authToken).map { "Bearer \($0)" }
        if !budget.retriedAfterRotation,
           request.allowsAuthenticationRecovery,
           !Self.isAuthExempt(path: request.path),
           urlRequest.value(forHTTPHeaderField: "Authorization") != currentBearer
        {
            budget.retriedAfterRotation = true
            HLLog.api.info("401 with a superseded bearer — retrying with the rotated session")
            urlRequest = try buildURLRequest(request)
            return true
        }
        guard await shouldRetryAfterUnauthorized(
            request: request,
            attemptedRefresh: &budget.attemptedRefresh,
            refusalCode: budget.refusalCode
        ) else {
            return false
        }
        urlRequest = try buildURLRequest(request)
        return true
    }

    private func shouldRetryAfterUnauthorized(
        request: APIRequest<some Any>,
        attemptedRefresh: inout Bool,
        refusalCode: String?
    ) async -> Bool {
        guard request.allowsAuthenticationRecovery else { return false }
        return await handleUnauthorizedAndShouldRetry(
            request: request,
            attemptedRefresh: &attemptedRefresh,
            refusalCode: refusalCode
        )
    }

    /// Coordinated 401-handling — the single path through which an `Unauthorized`
    /// response is resolved (extracted from `execute` to keep that loop's
    /// cyclomatic complexity bounded).
    ///
    /// One-shot Refresh-Try (siehe `17-error-handling.md §9` Algorithmus).
    /// Auth-Endpoints selbst (login/refresh/logout) überspringen den Refresh-Pfad
    /// — sie haben kein Refresh-Token-Konzept und der Server hat ihre 401s schon
    /// mit `Invalid credentials` etc. erklärt.
    ///
    /// **401-Cascade-Gating:** der Refresh liefert ein dreiwertiges
    /// ``RefreshOutcome``. Nur ``RefreshOutcome/authFailure`` (revoked/reuse/
    /// invalid → toter Token) triggert `onUnauthorized` (Logout-Cascade).
    /// ``RefreshOutcome/transient`` (Netzwerk/5xx/Rate-Limit beim Refresh selbst)
    /// lässt die Session unangetastet — sonst kippt ein vorübergehender Hiccup in
    /// einen Spurious-Logout-Storm. Single-Flight im `RefreshCoordinator` dedupt
    /// parallele 401s auf EINEN Refresh-Versuch.
    ///
    /// - Returns: `true` iff the original request should be retried (a fresh
    ///   bearer was obtained). `false` means the caller throws `.unauthorized`;
    ///   `onUnauthorized` has already fired on the genuine-auth-failure path.
    /// - Parameter attemptedRefresh: in/out flag so a single request never
    ///   refreshes more than once (a second 401 gives up).
    private func handleUnauthorizedAndShouldRetry(
        request: APIRequest<some Any>,
        attemptedRefresh: inout Bool,
        refusalCode: String? = nil
    ) async -> Bool {
        HLLog.api.warning("401 Unauthorized for \(request.path, privacy: .private)")
        if !attemptedRefresh,
           !Self.isAuthExempt(path: request.path),
           let refreshHandler
        {
            attemptedRefresh = true
            switch await refreshHandler() {
            case .refreshed:
                // Frischen Bearer-Token einbauen und wiederholen.
                return true
            case .transient:
                // Befund 3 (BUGHUNT-2-AUTH): with no refresh token there was
                // nothing to renew, and the refresh reports that as transient.
                // A 401 that names the bearer itself (expired, unknown, missing)
                // is then the server's verdict on a session that can never heal:
                // sign out. A 401 without such a code stays the old way.
                if Self.isUnrenewableSessionRefusal(
                    refusalCode: refusalCode,
                    hasRefreshToken: keychain.getString(forKey: KeychainKey.refreshToken) != nil
                ) {
                    break
                }
                // Refresh konnte transient nicht abschließen — NICHT ausloggen.
                // Der Request schlägt dieses eine Mal fehl; der nächste Versuch
                // refresht erneut.
                return false
            case .authFailure:
                // Toter Refresh-Token → echter Logout (onUnauthorized unten).
                break
            }
        }
        if let onUnauthorized {
            await onUnauthorized()
        }
        return false
    }

    /// Longest server-dictated wait (seconds) a single request sits out
    /// in-process before it re-sends. Every v1.39 limiter window that a sync
    /// path meets is 60 s, so a wait inside it is simply waited out.
    static let inRequestRateLimitCeiling: TimeInterval = 60

    /// Rate-limit-aware Delay-Picker. Bei `.rateLimited(retryAfter:)` wird
    /// genau der vom Server diktierte Wert (+ kleiner Jitter) verwendet —
    /// kein zusätzliches Exponential-Backoff. Sonst Standard-Backoff.
    ///
    /// A wait beyond ``inRequestRateLimitCeiling`` is thrown back
    /// instead of slept: re-sending after the ceiling but before the named
    /// instant only spends the bucket again. The caller owns the long wait
    /// (the outbox pauses its pass, an importer holds its window).
    private func rateLimitOrBackoffDelay(error: HLError, attempt: Int) throws -> UInt64 {
        if case let .rateLimited(retryAfter) = error, let retryAfter, retryAfter > 0 {
            guard retryAfter <= Self.inRequestRateLimitCeiling else { throw error }
            let jitter = Double.random(in: 0 ... 0.5)
            return UInt64((retryAfter + jitter) * 1_000_000_000)
        }
        return backoffDelay(attempt: attempt)
    }

    /// Auth-Endpoints sind selbst die Quelle des Refresh-Token-Flows — sie
    /// dürfen den 401→refresh-Bridge NICHT triggern, sonst gehen wir in einen
    /// Endlos-Refresh-Loop wenn der Server schon "Invalid credentials" sagt.
    private nonisolated static func isAuthExempt(path: String) -> Bool {
        path.hasPrefix("/api/auth/login")
            || path.hasPrefix("/api/auth/refresh")
            || path.hasPrefix("/api/auth/logout")
            || path.hasPrefix("/api/auth/passkey/")
            || path.hasPrefix("/api/auth/register")
            // The second-factor verify legs are pre-auth (the ticket, not
            // a Bearer, is the credential). A wrong/expired code returns 401/422
            // that must surface verbatim, NOT trigger the refresh→logout bridge.
            || path.hasPrefix("/api/auth/mfa")
            // The native OIDC token exchange is pre-auth (the one-time
            // handoff code + PKCE verifier are the credential, there is no Bearer
            // yet). Its single generic 401 (invalid/expired/used/PKCE-mismatch) is
            // a login failure that must surface, NOT trigger the refresh→logout
            // bridge.
            || path.hasPrefix("/api/auth/oidc")
    }

    /// The 401-body-preserving paths: a 401 here surfaces its typed
    /// `.server(401, code, message)` (via `ensureSuccess`) instead of collapsing
    /// to a bare `.unauthorized`, and the refresh→logout bridge is bypassed (there
    /// is nothing a token-refresh can fix on these legs).
    ///
    /// - `/api/auth/mfa/verify` (#37/H1) — the server returns 401 for BOTH a wrong
    ///   TOTP/recovery code ("Invalid code" → retry) and a dead ticket ("Invalid or
    ///   expired challenge" → eject); only the body distinguishes them. WebAuthn
    ///   verify (`/api/auth/mfa/webauthn/verify`) is deliberately NOT matched — a
    ///   rejected assertion keeps the bare-401 behaviour.
    /// - `/api/settings/account` (#37/#38 — v1.25 step-up) — an MFA-enrolled account
    ///   delete is gated behind a fresh-MFA step-up that is COOKIE-ONLY, so a native
    ///   Bearer session can never satisfy it and gets `401 auth.stepup.required`.
    ///   That is NOT a dead session (a refresh would succeed then 401 again, reading
    ///   as a bogus "please re-login"), so the body must survive for the delete flow
    ///   to detect it and route the user to the web deletion page. This path is
    ///   ONLY ever the account-delete DELETE, so preserving all its 401s is safe.
    /// - **Any path, by code:** a 401 whose body carries an
    ///   `auth.stepup.*` / `auth.reproof.*` code (``SecurityStepUp/isProofRefusal(body:)``)
    ///   also surfaces verbatim — the token was fine, the action wants a fresh
    ///   proof. This covers `POST /api/share-links`, `POST /api/mcp/tokens`,
    ///   `POST /api/export/encrypted` and `GET /api/export?type=all` without
    ///   listing them here: a path entry would also keep a genuinely expired
    ///   token on those routes from refreshing.
    /// - `/api/auth/passkey/login-verify` (server v1.42) —
    ///   a refused passkey sign-in answers 401 with `passkey.challenge.expired`
    ///   or `passkey.verification.failed`. No session exists on this leg, so
    ///   there is nothing to refresh; the code tells the sign-in form which
    ///   sentence to show.
    /// `internal` — the one-shot file-upload path in `APIClient+FileUpload.swift`
    /// consults the same allowlist, so the two 401 policies cannot drift.
    nonisolated static func preserves401Body(path: String) -> Bool {
        path.hasPrefix("/api/auth/mfa/verify")
            || path == "/api/auth/passkey/login-verify"
            || path == "/api/settings/account"
            // Parity item 2.5 — `DELETE /api/settings/data` sits behind the same
            // `requireFreshMfaIfEnrolled` gate as the account delete above and
            // answers `401 auth.stepup.required` for an MFA-enrolled account.
            // Without this entry the 401 would be consumed by the refresh-then-
            // logout cascade and `ResetDataScreen` could never distinguish
            // "step up on the web" from "your session died", showing a
            // misleading re-login prompt for a perfectly valid session.
            || path == "/api/settings/data"
            // Native 2FA: `step-up`'s generic-401 factor re-proof and the
            // `…/me/mfa/*` `401 auth.stepup.required` must surface verbatim, not
            // collapse to `.unauthorized` + the refresh→logout bridge (the token
            // is valid; the store branches on the body to re-prompt the ceremony).
            || path.hasPrefix("/api/auth/step-up")
            || path.hasPrefix("/api/auth/me/mfa")
    }

    // Existing URL construction covers encoded paths, query items, auth, device
    // headers, idempotency, and body types as one ordered security boundary.
    // `internal` — see `decodePayload`. The file-upload route builds its request
    // here so that boundary stays one place rather than two.
    // swiftlint:disable:next cyclomatic_complexity
    func buildURLRequest(_ request: APIRequest<some Any>) throws -> URLRequest {
        // `request.path` is an absolute, already-valid path whose opaque segments
        // are percent-encoded by the caller where needed. Append it via
        // `percentEncodedPath` so that encoding is PRESERVED — `URL.appendingPathComponent`
        // is a FILE-path API that re-encodes any `%`, turning a caller's `%2F` into
        // `%252F` (double-encoding opaque keys so the server can't match the resource).
        // Kein Server eingerichtet → typisierter Einrichtungsfehler, bevor
        // überhaupt ein Transport anläuft. Die App bringt keinen Default-Host
        // mit; ein erfundener Platzhalter würde daraus nur einen
        // Netzwerkfehler an der falschen Stelle machen.
        guard let configuredBaseURL = environment.baseURL else {
            throw HLError.serverNotConfigured
        }
        guard var components = URLComponents(url: configuredBaseURL, resolvingAgainstBaseURL: false) else {
            throw HLError.unknown("Could not build URL for \(request.path)")
        }
        // `request.path` always begins with "/"; drop any trailing slash a
        // self-hosted `baseURL` may carry so the join never doubles it.
        var basePath = components.percentEncodedPath
        if basePath.hasSuffix("/") { basePath.removeLast() }
        components.percentEncodedPath = basePath + request.path
        if !request.query.isEmpty {
            components.queryItems = request.query.map(URLQueryItem.init(name:value:))
        }
        guard let finalURL = components.url else {
            throw HLError.unknown("Could not build URL for \(request.path)")
        }

        var req = URLRequest(url: finalURL)
        req.httpMethod = request.method.rawValue
        // Befund 1: the bearer is the only credential this client sends. See
        // ``disableCookies(_:)``.
        req.httpShouldHandleCookies = false
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        // #176 — the interface language, always. URLSession fills the header
        // from the bundle's preferred localizations, which a per-app language
        // usually but not provably follows; the server words the Today texts
        // in this language on a Bearer request, so it is set here explicitly.
        req.setValue(AppLanguage.current.acceptLanguageHeader, forHTTPHeaderField: "Accept-Language")

        if let body = request.body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            compressBatchBody(of: &req, path: request.path, method: request.method)
        }

        // #2 — a request bound to an account (the outbox replay binds each
        // row's owner) is built only while that account is signed in. Read
        // here, beside the bearer, so a rebuild for a retry asks again.
        guard RequestOwnerBinding.admits(signedIn: keychain.getString(forKey: KeychainKey.userID)) else {
            throw HLError.authenticatedSessionChanged
        }
        // The bearer goes to the origin that issued it and nowhere else
        // (`CredentialHostBinding`). A refused origin strips every
        // `Authorization`, including a lease's pinned one below.
        let credentialsAdmitted = try admitsStoredCredentials(to: finalURL, path: request.path)
        if credentialsAdmitted, let token = keychain.getString(forKey: KeychainKey.authToken) {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        // `X-Device-Id` ist Pflicht auf Auth-Flows (siehe `05-auth-flows.md §9`)
        // und ein Audit-Breadcrumb auf allen anderen Requests. Wir senden ihn
        // global — billiger als pro Endpoint zu unterscheiden, und der Server
        // ignoriert das Feld auf Read-Routen einfach.
        if let device = try? keychain.deviceID() {
            req.setValue(device, forHTTPHeaderField: "X-Device-Id")
        }

        // Cloudflare Access, Pangolin and other proxy headers.
        environment.applyAccessHeaders(to: &req)

        // An EMPTY key means "this route does not evaluate one"
        // (``IdempotencyKey/notSent``) — omit the header entirely rather than
        // send a blank one, which would assert an idempotency contract that
        // does not exist on that route.
        if request.method.requiresIdempotency, !request.idempotencyKey.headerValue.isEmpty {
            req.setValue(request.idempotencyKey.headerValue, forHTTPHeaderField: "Idempotency-Key")
        }

        DeclaredNewNames.declare(on: &req, method: request.method)
        for (key, value) in request.extraHeaders {
            req.setValue(value, forHTTPHeaderField: key)
        }
        if !credentialsAdmitted { req.setValue(nil, forHTTPHeaderField: "Authorization") }

        try applySelectedAccount(to: &req, request: request)

        if request.method == .get { req.cachePolicy = .reloadRevalidatingCacheData }

        #if DEBUG
            // HLLogger redacts intern: URL → scheme://host, Bearer/Token/UUID → Marker.
            // DEBUG-only request trace; the sanitizer reduces the URL to scheme://host
            // before it reaches OSLog, so no path/query can surface in sysdiagnose.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.api.debug("→ \(req.httpMethod ?? "?", privacy: .public) \(finalURL.absoluteString, privacy: .public)")
        #endif

        return req
    }

    private func applySelectedAccount(
        to urlRequest: inout URLRequest,
        request: APIRequest<some Any>
    ) throws {
        let header = "X-HealthLog-Account"
        guard !request.extraHeaders.keys.contains(where: { $0.caseInsensitiveCompare(header) == .orderedSame }) else {
            throw HLError.server(
                status: 403,
                code: "sharing.client.selector_not_centralized",
                message: "Account selector must be applied by APIClient"
            )
        }
        guard let selectedAccount else { return }
        let route = Self.recordRoute(for: request.path, method: request.method)
        if route == .actor { return }
        guard route.admits(selectedAccount, method: request.method) else {
            throw Self.localSharingDenial()
        }
        urlRequest.setValue(selectedAccount.accountId, forHTTPHeaderField: header)
    }

    enum RecordRoute: Equatable {
        case actor
        /// A section route that only a managed profile's guardian reaches
        /// (`requireRecordAuth("guardian", …)`, server v1.48.0).
        case guardian(AccountAccessSection)
        /// A guardian surface over the whole managed profile
        /// (`requireGuardianAuth`, the `/api/record-settings` family).
        case guardianRecord
        /// A section route that takes a MANAGE grant on every method.
        case manage(AccountAccessSection)
        case section(AccountAccessSection)
        case wholeRecord
        /// A question to the whole record whose words ride the body of a POST
        /// (`requireRecordAuth("read", "record", { readOverPost: true })`): it
        /// changes nothing, so a READ grant is enough.
        case wholeRecordQuery
        case unclassified

        /// Whether the selected grant reaches this route under `method`.
        func admits(_ account: AccountAccessEntry, method: HTTPMethod) -> Bool {
            switch self {
            case .actor: true
            case let .guardian(section): account.allowsGuardian(section: section)
            case .guardianRecord: account.isGuardianOfManagedProfile
            case let .manage(section): account.level == .manage && account.allows(section: section, write: true)
            case let .section(section): account.allows(section: section, write: method != .get)
            case .wholeRecord: account.allowsWholeRecord(write: method != .get)
            case .wholeRecordQuery: account.allowsWholeRecord(write: false)
            case .unclassified: false
            }
        }
    }

    nonisolated static func recordRoute(for path: String, method: HTTPMethod = .get) -> RecordRoute {
        let actorPrefixes = [
            "/api/auth", "/api/account", "/api/meta", "/api/health", "/api/version",
            "/api/devices", "/api/notifications", "/api/integrations", "/api/import",
            "/api/workouts", "/api/insights/ecg", "/api/settings/module-list-layout"
        ]
        if actorPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return .actor
        }
        // Apple Health sync is the owner's own device writing its own record;
        // these routes are owner-only and never take a record selector.
        if path == "/api/symptoms/events/batch" || path.hasSuffix("/by-external-ids") {
            return .actor
        }
        // The caller's own answers about the Wallet card (the relay hint and
        // the swiped-away "ready" push) are kept per person, not per record:
        // they go out without a selector, whichever record is on screen.
        if emergencyCardActorPaths.contains(path) {
            return .actor
        }
        if let guarded = guardedRecordRoute(for: path, method: method) {
            return guarded
        }
        let sections: [(String, AccountAccessSection)] = [
            ("/api/measurements", .measurements), ("/api/custom-metrics", .measurements),
            // The activity calendar reads the measurements (server
            // `requireRecordAuth("read", "measurements")`).
            ("/api/activity/calendar", .measurements),
            ("/api/medications", .medications),
            ("/api/biomarkers", .labs), ("/api/labs", .labs),
            ("/api/allergies", .profile), ("/api/family-history", .profile),
            ("/api/anamnesis", .profile), ("/api/encounters", .profile),
            ("/api/vaccinations", .profile),
            // The address book of the doctors a visit names (server
            // `requireRecordAuth(…, "profile")`).
            ("/api/practitioners", .profile),
            ("/api/illness", .illness),
            ("/api/symptoms", .illness),
            ("/api/mood", .mind), ("/api/mental-health", .mind),
            ("/api/cycle", .cycle),
            ("/api/documents", .documents)
        ]
        if let section = sections.first(where: { path == $0.0 || path.hasPrefix($0.0 + "/") })?.1 {
            return .section(section)
        }
        // The timeline admits the whole record only (server
        // v1.47.0 `requireRecordAuth("read", "record")`), never a scoped grant.
        let wholeRecordPrefixes = ["/api/dashboard", "/api/insights", "/api/export/health-record", "/api/timeline"]
        if wholeRecordPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return .wholeRecord
        }
        // The search over the record (#289), the one POST that only reads.
        if path == recordSearchPath, method == .post { return .wholeRecordQuery }
        return .unclassified
    }

    /// The search over the whole record (#289). Here, because the client is
    /// compiled into the widgets as well and the search is not.
    nonisolated static let recordSearchPath = "/api/search"

    /// The emergency-card routes that are about the caller, not the record
    /// (#193): everything else under `/api/emergency-card` is the
    /// guardian's (``guardedRecordRoute(for:method:)``).
    nonisolated static let emergencyCardActorPaths: Set<String> = [
        "/api/emergency-card/wallet/apple/relay-hint",
        "/api/emergency-card/wallet/apple/ready-push/dismiss"
    ]

    /// The routes whose need depends on the method or on the managed-profile
    /// marker (server v1.48.0): `record-settings`, the document vault and
    /// the seizure diary. `nil` for every other path.
    private nonisolated static func guardedRecordRoute(for path: String, method: HTTPMethod) -> RecordRoute? {
        // The emergency card's Wallet routes take `requireGuardianAuth()`
        // like `record-settings` (server 1.50, #193). The profile behind
        // the card takes the owner rule of `requireAuth()`, which admits the
        // same guardian and nobody else (#280).
        let guardianPrefixes = ["/api/record-settings", "/api/emergency-card", "/api/anamnesis/emergency"]
        if guardianPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            return .guardianRecord
        }
        // The vault: reads on the section, changes for the guardian, the
        // source integrations and the purge for the owner only.
        switch DocumentRouteAccess.need(path: path, method: method) {
        case .read?: return .section(.documents)
        case .guardian?: return .guardian(.documents)
        case .ownerOnly?: return .unclassified
        case nil: break
        }
        // The seizure diary rides the illness section (server table, dev
        // #191): reads on READ, a new seizure and a rescue dose on WRITE,
        // every edit, delete, type and the rule on MANAGE.
        // Imaging exams ride the labs section (server 1.50, #203): reads
        // and a new exam on WRITE, an edit and a delete on MANAGE.
        if ImagingRoutePaths.isImaging(path) {
            return ImagingRoutePaths.isSectionLevel(path, method: method) ? .section(.labs) : .manage(.labs)
        }
        // The symptom list belongs to the record's owner: a delegate picks from
        // it, defining takes MANAGE (#285).
        let definitions = SymptomEventsRepository.definitionsPath
        if method != .get, path == definitions || path.hasPrefix(definitions + "/") {
            return .manage(.illness)
        }
        guard path == "/api/seizures" || path.hasPrefix("/api/seizures/") else { return nil }
        if method == .get || (method == .post && SeizureRoutePaths.isWriteLevelPost(path)) {
            return .section(.illness)
        }
        return .manage(.illness)
    }

    private nonisolated static func localSharingDenial() -> HLError {
        .server(
            status: 403,
            code: "sharing.client.access.denied",
            message: "Selected record does not admit this request"
        )
    }

    /// `internal` — see `decodePayload`.
    func ensureSuccess(response: HTTPURLResponse, data: Data) throws {
        guard !(200 ... 299).contains(response.statusCode) else { return }
        // The ONE response header the replay path needs, read here
        // because here is where the status and the headers are still together;
        // everything downstream sees only the thrown error. `409` +
        // `X-Idempotent-Replay: false` is the server still processing the FIRST
        // request under this key, i.e. "retry later" — never a rejection to bin
        // the write over. Deliberately ahead of the envelope decode: this shape
        // carries prose and no `errorCode`, so there is nothing to match on.
        if response.statusCode == 409, Self.reportsIdempotentReplayInFlight(response) {
            throw HLError.idempotencyReplayInFlight
        }
        let envelope = try? decoder.decode(APIEnvelope<EmptyPayload>.self, from: data)
        // HealthLog#2174 — on the measurement batch route the same in-flight
        // conflict also arrives as a bare `409 http.conflict`, without the
        // header. Only a `409` the server marks as a replay (`true`) keeps its
        // plain server-error shape.
        if response.statusCode == 409,
           Self.isBatchConflictInFlight(response, code: envelope?.meta?.errorCode ?? envelope?.errorCode)
        {
            throw HLError.idempotencyReplayInFlight
        }
        // Server 1.50 — the first `403 auth.mfa.enrollment_required` of a
        // session holds every further request (`APIClient+MfaEnrollmentHold`).
        noteMfaEnrollmentRefusal(status: response.statusCode, errorCode: envelope?.meta?.errorCode, url: response.url)
        // Module-gate rejection: `403` + `meta.errorCode ==
        // "module.disabled"` + `meta.module: "<key>"`. We honour the typed
        // error only when BOTH (a) status is 403 AND (b) the meta carries the
        // module.disabled code with a non-empty module key. Any other shape
        // falls through to the generic server-error path. Mirrors the
        // assistant-disabled hop: fire-and-forget into ModuleGate so the
        // surface disappears on the next render tick, while the typed
        // `HLError.moduleDisabled(_:)` stays the authoritative signal.
        // v1.18.1 — the born-gated illness module 403s with `errorCode:
        // "illness.disabled"` (not the generic `module.disabled`), but carries the
        // same `meta.module: "illness"`. Treat it on the SAME typed path so the
        // gate auto-mirrors OFF and the surface disappears immediately, exactly
        // like every other module. `IllnessRepository.isIllnessDisabled` already
        // recognises both the typed `.moduleDisabled("illness")` and the raw form.
        // #240: the cycle and seizure guards answer with their own codes
        // (`cycle.disabled` without `meta.module`), read on the same path.
        if response.statusCode == 403, let meta = envelope?.meta,
           let module = Self.disabledModule(errorCode: meta.errorCode, module: meta.module)
        {
            if let handler = onModuleDisabled {
                Task { await handler(module) }
            }
            // Beside an AI refusal the module code carries
            // `meta.capability` + `meta.reason`; hand those to the capability
            // gate too, so the surface can name the reason.
            if let refusal = AIRefusal.moduleRefusal(meta: meta), let handler = onAIRefusal {
                Task { await handler(refusal) }
            }
            throw HLError.moduleDisabled(module)
        }
        // An AI refusal. Server v1.39 carries the code in
        // `meta.errorCode` next to `meta.capability` / `meta.reason` /
        // `meta.module`; the pre-v1.39 top-level `errorCode` is the fallback.
        // Before this read the top level only, so no v1.39 refusal was ever
        // recognised. Every `assistant.disabled.<switch>` (incl. the overall
        // `enabled` and switches this build does not know) on a 403, and
        // `ai.record.notPermitted` / `ai.provider.none` / `ai.unavailable` on any
        // status, become the typed error. Mirrored fire-and-forget into
        // `AICapabilityGate`; the thrown error is the authoritative signal.
        if let refusal = AIRefusal.from(
            status: response.statusCode,
            meta: envelope?.meta,
            topLevelCode: envelope?.errorCode
        ) {
            if let handler = onAIRefusal {
                Task { await handler(refusal) }
            }
            throw HLError.aiUnavailable(refusal)
        }
        // v1.35.0 — a refusal that states WHICH rule it missed throws
        // its own typed error; every other envelope falls through (see
        // `APIRefusal`).
        try APIRefusal.throwIfReasoned(envelope?.meta)
        let msg = envelope?.error ?? "HTTP \(response.statusCode)"
        // v1.39.1 names the batch route's schema refusal and lists the
        // offending entries under `details.issues`; the uploader splits on it.
        if let invalid = MeasurementBatchInvalid.from(
            path: response.url?.path ?? "",
            status: response.statusCode,
            code: envelope?.meta?.errorCode,
            body: data
        ) {
            throw invalid
        }
        // Contract 1.49.0 §3.3 — an occupied pin names the take that holds
        // the slot under `meta`; the notice says when it was taken.
        try IntakeWriteRefusal.throwIfPinHeld(
            path: response.url?.path ?? "", status: response.statusCode, code: envelope?.meta?.errorCode, body: data
        )
        // The routes whose 422 names its fields under `details.issues[]`.
        try Self.throwIfIssuesRefusal(path: response.url?.path ?? "", status: response.statusCode, body: data)
        // The opted-in routes whose `meta` carries detail the
        // surface shows (refused leaf ids, a relay's answer). Every other
        // refusal keeps the `HLError.server` shape below (see `APIRefusalDetail`).
        if let detail = APIRefusalDetail.detail(
            path: response.url?.path ?? "",
            status: response.statusCode,
            meta: envelope?.meta,
            message: msg
        ) {
            throw detail
        }
        // The typed discriminator lives in `meta.errorCode` (server v1.39 puts
        // every code there, e.g. `consent.ai.required`,
        // `documents.inbound.providerUnsupported`); the top-level `errorCode` is
        // the pre-v1.39 fallback. Prefer the nested one.
        // Server 1.49.0: a refused field names its allowed range
        // (`details.issues[].minimum/maximum`); the message then says it.
        throw HLError.server(
            status: response.statusCode,
            code: HLError.refusalCode(response.statusCode, envelope?.meta, fallback: envelope?.errorCode),
            message: APIValidationBounds.message(status: response.statusCode, serverMessage: envelope?.error, body: data) ?? msg
        )
    }

    /// The server's idempotency verdict header. `false` on a `409`
    /// means a request with the same key is IN FLIGHT (retry later); `true` on a
    /// `2xx` means the body is the first request's answer replayed, which the
    /// success path already treats as delivery and needs no branch of its own.
    static let idempotentReplayHeader = "X-Idempotent-Replay"

    /// `true` when the response explicitly reports the key as NOT yet replayed.
    /// A missing or unparsable header reads as `false`, so an unrelated `409`
    /// keeps its established non-retriable handling.
    nonisolated static func reportsIdempotentReplayInFlight(_ response: HTTPURLResponse) -> Bool {
        guard let raw = response.value(forHTTPHeaderField: idempotentReplayHeader) else { return false }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "false"
    }

    /// A `409` on `POST /api/measurements/batch` with no code or
    /// `http.conflict`, not marked `X-Idempotent-Replay: true`: the first
    /// request under this key is still running (HealthLog#2174).
    nonisolated static func isBatchConflictInFlight(_ response: HTTPURLResponse, code: String?) -> Bool {
        guard response.url?.path.hasSuffix(MeasurementBatchInvalid.routeSuffix) == true,
              code == nil || code == "http.conflict" else { return false }
        let replay = response.value(forHTTPHeaderField: idempotentReplayHeader)
        return replay?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "true"
    }

    private func backoffDelay(attempt: Int) -> UInt64 {
        let base = 0.25 // 250ms
        let cap = 5.0
        let exponential = min(cap, base * Foundation.pow(2.0, Double(attempt - 1)))
        let jitter = Double.random(in: -0.2 ... 0.2) * exponential
        let seconds = max(0.05, exponential + jitter)
        return UInt64(seconds * 1_000_000_000)
    }

    /// `internal` — see `decodePayload`.
    func mapURLError(_ err: URLError) -> HLError {
        switch err.code {
        case .timedOut: .network(.timeout)
        case .notConnectedToInternet: .offline
        // Severed mid-load: a write may have reached the server.
        case .networkConnectionLost: .network(.connectionLost)
        case .cannotFindHost, .dnsLookupFailed: .network(.dnsFailure)
        case .secureConnectionFailed, .serverCertificateUntrusted, .clientCertificateRejected, .clientCertificateRequired:
            .network(.sslPinning)
        case .cancelled: .canceled
        default: .network(.other(err.localizedDescription))
        }
    }

    /// ``mapURLError(_:)`` for one request. A write (any non-GET that is
    /// neither an interactive auth leg nor a stream) cut off on the wire while
    /// its task is still running was not cancelled by anyone who meant it: the
    /// app was suspended, a background window ended, or the certificate pin
    /// failed (`APIClient+Pinning` cancels the challenge). That becomes
    /// `.network(.writeCancelled)`, which the repositories queue in the outbox
    /// under the request's own idempotency key instead of rolling back. A
    /// cancelled task, a read, a login and a coach stream keep `.canceled`.
    func mapURLError(_ err: URLError, sending request: APIRequest<some Any>) -> HLError {
        let mapped = mapURLError(err)
        guard mapped == .canceled, !Task.isCancelled, isQueueableWrite(request) else { return mapped }
        return .network(.writeCancelled)
    }

    /// ``mapURLError(_:sending:)`` with what the attempt showed. A write that
    /// found no connection was never sent (`.offline`): the outbox keeps it as an
    /// ordinary queued row, at any age. When an earlier attempt of the same
    /// request may have landed, the answer is the one that says so (`.timeout`).
    /// Reads and sign-in keep their wording, nothing about them is queued.
    private func mapURLError(
        _ err: URLError,
        sending request: APIRequest<some Any>,
        trace: AttemptTrace,
        sentBefore: Bool
    ) -> HLError {
        let mapped = mapURLError(err, sending: request)
        guard isQueueableWrite(request), !trace.mayHaveLeftTheDevice,
              AttemptTrace.isConnectionFailure(err.code) || (trace.stoppedWaiting && !Task.isCancelled) else { return mapped }
        return sentBefore ? .network(.timeout) : .offline
    }

    /// Any write that is neither an interactive auth leg nor a stream.
    private func isQueueableWrite(_ request: APIRequest<some Any>) -> Bool {
        request.method != .get && !request.failFast && !request.streaming
    }

    /// Swaps only the access headers, signed in or not.
    /// The address, and with it the pinned host and the session the token was
    /// issued on, stays as it is, so there is nothing for the M-2 guard of
    /// ``setEnvironment(_:)`` to protect. Every request built after this
    /// returns carries the new list: the API calls, the health probe and the
    /// web-login probe all read it from ``environment``.
    ///
    /// - Parameter stored: the user's list as stored in the Keychain; it is
    ///   merged over the build-time Cloudflare pair again.
    public func setAccessHeaders(_ stored: [ServerAccessHeader]) {
        environment = environment.replacingStoredAccessHeaders(stored)
    }
}

// Note: the ISO8601 date-decoding helpers that used to live at the bottom of
// this file now sit next to their siblings in `Util/JSONDecoder+HLDefault.swift`
// (pure move, no behaviour change) — they were Foundation-only helpers with no
// relation to the transport core, and this file is at its `file_length` ceiling.
