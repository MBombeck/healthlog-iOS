import Foundation

// MARK: - The refresh never leaves without its device id

extension AuthService {
    /// How often ``deviceIDForRefresh()`` asks the Keychain before it gives up.
    static let refreshDeviceIDAttempts = 3
    /// Pause between two of those reads. Short on purpose: the refresh sits in
    /// front of a request the person is waiting for.
    static let refreshDeviceIDRetryDelay: Duration = .milliseconds(150)

    /// The install's device id for `POST /api/auth/refresh`, read with a short
    /// retry.
    ///
    /// **Why.** Since server v1.39.3 the refresh route refuses a refresh token
    /// that is bound to a device when the request carries no `X-Device-Id`:
    /// `401 auth.refresh.invalid`, which ``RefreshOutcome`` correctly reads as a
    /// dead token — the person is signed out. `APIClient.buildURLRequest` sends
    /// the header only when `keychain.deviceID()` succeeds (`try?`), so a single
    /// failed Keychain read at refresh time (protected data not yet available,
    /// a transient `SecItem` error) used to send the refresh without it.
    ///
    /// A miss is retried a few times; if the id still cannot be read, the
    /// caller answers ``RefreshOutcome/transient`` without sending anything.
    /// The access token stays, the request fails this once, and the next 401
    /// refreshes again — the same stance as a refresh that hits no network.
    func deviceIDForRefresh() async -> String? {
        for attempt in 1 ... Self.refreshDeviceIDAttempts {
            if let id = try? keychain.deviceID(), !id.isEmpty {
                return id
            }
            if attempt < Self.refreshDeviceIDAttempts {
                try? await Task.sleep(for: Self.refreshDeviceIDRetryDelay)
            }
        }
        HLLog.auth.warning("Refresh deferred: the device id could not be read from the Keychain.")
        return nil
    }

    /// `POST /api/auth/refresh` with the device id pinned as an explicit header.
    ///
    /// `extraHeaders` are applied after the client's own `X-Device-Id`, so the
    /// id read above is what goes out even if a second Keychain read inside
    /// `buildURLRequest` fails. `maxRetries: 0` — the token is one-time-use
    /// (a resend would be reuse → family revoked); `failFast` — the auth
    /// session.
    static func refreshRequest(
        body: some Encodable,
        deviceID: String
    ) throws -> APIRequest<NativeLoginResponse> {
        try APIRequest(
            method: .post,
            path: "/api/auth/refresh",
            body: JSONEncoder.hlDefault.encode(body),
            extraHeaders: ["X-Device-Id": deviceID],
            maxRetries: 0,
            failFast: true
        )
    }
}

extension AuthService {
    /// **#191 — `409 auth.refresh.superseded`: another refresh of the same
    /// session won the race.** Not terminal. The winner (another request of
    /// this app, the widget or an intent) persists the rotated pair; this one
    /// re-reads the stored pair instead of retrying with the token it sent,
    /// which the server would answer as a replay (`401 auth.refresh.reuse`,
    /// terminal). Rotated pair found → ``RefreshOutcome/refreshed`` (the caller
    /// resends with the stored bearer). Not yet there → one short wait for the
    /// winner's write, then ``RefreshOutcome/transient``: the session stays,
    /// the next request tries again.
    func adoptWinnerOfRefreshRace(
        sentRefreshToken: String,
        generation: UInt64,
        winnerWriteWait: Duration = .milliseconds(300)
    ) async -> RefreshOutcome {
        /// A sign-out or account switch in between: the stored pair is not
        /// this session's winner.
        func rotated() -> Bool {
            guard generation == credentialPersistenceGeneration,
                  let stored = keychain.getString(forKey: KeychainKey.refreshToken) else { return false }
            return stored != sentRefreshToken
        }
        if rotated() { return .refreshed }
        try? await Task.sleep(for: winnerWriteWait)
        if rotated() { return .refreshed }
        HLLog.auth.notice("Refresh superseded; the winner's pair is not stored yet, session kept.")
        return .transient
    }
}

// MARK: - The refresh runs under background time (#1741)

extension AuthService {
    /// The lease name; a fixed literal, never data.
    static let refreshLeaseName = "auth.refresh"

    /// Runs ``sendRefresh(_:sentRefreshToken:generation:)`` under a
    /// background-execution lease that is taken BEFORE the send and released
    /// once the rotated pair is in the Keychain, or the refresh has failed.
    ///
    /// **Why (#1741).** The server rotates the refresh token with every call.
    /// When iOS suspends the app while the response is on the wire, the app
    /// keeps the token the server has already spent; the next refresh is a
    /// replay, `401 auth.refresh.reuse`, and the person is signed out. The
    /// assertion buys the seconds the response needs to land and be persisted.
    ///
    /// **Expiry breaks nothing.** On expiry the production lease cancels the
    /// body's task. A cancelled send would throw the server's answer away, the
    /// very loss this lease guards against, so the refresh runs in its own
    /// task, which does not inherit that cancellation: it completes (or is
    /// suspended and completes on resume) and persists the pair like any other.
    ///
    /// **A refused lease sends nothing** and answers ``RefreshOutcome/transient``:
    /// no time means no safe window for a single-use token. The session stays,
    /// the request fails this once, the next 401 refreshes again.
    func leasedRefresh(
        _ req: APIRequest<NativeLoginResponse>,
        sentRefreshToken: String,
        generation: UInt64
    ) async -> RefreshOutcome {
        let leased = try? await refreshLease.withLease(named: Self.refreshLeaseName) { [self] in
            await Task {
                await sendRefresh(req, sentRefreshToken: sentRefreshToken, generation: generation)
            }.value
        }
        guard let outcome = leased else {
            HLLog.auth.notice("Refresh deferred: no background execution time was granted.")
            return .transient
        }
        return outcome
    }
}
