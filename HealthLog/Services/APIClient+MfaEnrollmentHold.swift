import CryptoKit
import Foundation

/// **Server 1.50 — the second-factor hold.**
///
/// From 1.50 a second-factor policy is checked on every request. Once an
/// account is past its grace period, `POST /api/auth/refresh` and every route
/// a `["*"]` sign-in token reaches answer `403` with `meta.errorCode`
/// `auth.mfa.enrollment_required` (MBombeck/HealthLog#1564,
/// `src/lib/auth/mfa-confinement.ts`). The refresh token is not consumed: the
/// same session works again once the person adds a factor in a browser.
///
/// Without a hold every refresh, outbox row, sync pass and poll would keep
/// asking and keep getting the same answer. The client therefore stops at the
/// first such answer: until the hold is released, every request the server
/// would refuse anyway fails here with ``HLError/mfaEnrollmentRequired``,
/// without going out. What stays open is what the server leaves open to a
/// confined session (reading the account, signing out, enrolling) and every
/// sign-in door.
///
/// The hold belongs to the session it was raised for. It is keyed by the
/// stored refresh token (the access token when there is none), so a sign-out
/// or another sign-in ends it on its own; nothing has to remember to clear it.
/// It never touches the Keychain.
struct MfaEnrollmentHoldState {
    /// A digest of the credential the hold was raised for (never the
    /// credential itself). `nil`: no hold.
    var credential: SHA256Digest?
    /// Told once per raise, so the gate rises on the same tick.
    var onEngaged: (@Sendable () async -> Void)?
    /// #199: the server's own list (`/api/auth/me`
    /// `mfaEnrollment.openPaths`). `nil`: none read, the built-in list holds.
    var openPaths: [MfaOpenPath]?
}

/// One entry of `mfaEnrollment.openPaths` on `/api/auth/me` (#199,
/// server 1.50): a route a confined session may still call.
public struct MfaOpenPath: Decodable, Sendable, Equatable {
    public let path: String
    /// `match: "prefix"`; anything else (`exact`) matches the path itself.
    public let isPrefix: Bool
    /// Upper-cased methods; `nil` (`methods: null`) is every method.
    public let methods: Set<String>?

    public init(path: String, isPrefix: Bool = false, methods: Set<String>? = nil) {
        self.path = path
        self.isPrefix = isPrefix
        self.methods = methods.map { Set($0.map { $0.uppercased() }) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        // Only an `/api/…` route can widen what passes.
        guard path.hasPrefix("/api/") else {
            throw DecodingError.dataCorruptedError(forKey: .path, in: c, debugDescription: "Not an API path")
        }
        let match = try? c.decodeIfPresent(String.self, forKey: .match)
        let methods = try? c.decodeIfPresent([String].self, forKey: .methods)
        self.init(path: path, isPrefix: match == "prefix", methods: methods.map(Set.init))
    }

    private enum CodingKeys: String, CodingKey {
        case path, match, methods
    }

    func matches(path candidate: String, method: String) -> Bool {
        let pathMatches = isPrefix ? candidate.hasPrefix(path) : candidate == path
        guard pathMatches else { return false }
        return methods.map { $0.contains(method.uppercased()) } ?? true
    }

    /// `openPaths` read leniently: an entry that does not decode is left
    /// out; a value that is no list is no list.
    static func lossy(_ entries: [LossyEntry]?) -> [MfaOpenPath]? {
        entries.map { $0.compactMap(\.value) }
    }

    struct LossyEntry: Decodable, Sendable, Equatable {
        let value: MfaOpenPath?
        init(from decoder: Decoder) throws {
            value = try? MfaOpenPath(from: decoder)
        }
    }
}

extension APIClient {
    /// The server's code for the confinement.
    nonisolated static let mfaEnrollmentRequiredCode = APIRefusal.mfaEnrollmentRequiredCode

    /// Whether the hold applies to the session stored right now.
    public var isMfaEnrollmentHeld: Bool {
        guard let held = mfaEnrollmentHold.credential else { return false }
        return held == currentHoldCredential()
    }

    /// Composition-root setter. The closure runs fire-and-forget each time the
    /// hold is raised (not on every refused request). A hold raised before
    /// the handler was set is told at once, so no raise goes unheard.
    public func setMfaEnrollmentHandler(_ handler: @escaping @Sendable () async -> Void) {
        mfaEnrollmentHold.onEngaged = handler
        if isMfaEnrollmentHeld {
            Task { await handler() }
        }
    }

    /// Raises the hold for the stored session. A no-op without one.
    public func engageMfaEnrollmentHold() {
        guard let credential = currentHoldCredential() else { return }
        let wasHeld = isMfaEnrollmentHeld
        mfaEnrollmentHold.credential = credential
        guard !wasHeld else { return }
        HLLog.api.notice("Second factor required by the server: requests held until it is set up")
        if let handler = mfaEnrollmentHold.onEngaged {
            Task { await handler() }
        }
    }

    /// Lets requests out again, for the one re-check after the person comes
    /// back ("Erneut prüfen", the app in the foreground). The next `403` of
    /// the same kind raises it again.
    public func releaseMfaEnrollmentHold() {
        guard mfaEnrollmentHold.credential != nil else { return }
        mfaEnrollmentHold.credential = nil
        // A `/me` answer from before the release must not stand in for the
        // re-check.
        invalidateAuthMeSnapshot()
    }

    /// The server's list from `/api/auth/me` (#199), `nil` when the
    /// answer carried none: the built-in list holds again.
    public func setMfaEnrollmentOpenPaths(_ openPaths: [MfaOpenPath]?) {
        mfaEnrollmentHold.openPaths = openPaths
    }

    /// Thrown before a request goes out while the hold applies and the
    /// server would refuse the route anyway.
    func refuseWhileMfaEnrollmentHeld(path: String, method: HTTPMethod = .get, body: Data? = nil) throws {
        guard isMfaEnrollmentHeld else { return }
        guard !Self.passesMfaEnrollmentHold(
            path: path,
            method: method,
            body: body,
            openPaths: mfaEnrollmentHold.openPaths
        ) else { return }
        throw HLError.mfaEnrollmentRequired
    }

    /// Reads a refusal off a response. A sign-in door that answers the code
    /// has no session to hold (a new sign-in is refused, nothing more);
    /// refresh and every other route do.
    func noteMfaEnrollmentRefusal(status: Int, errorCode: String?, url: URL?) {
        guard status == 403, errorCode == Self.mfaEnrollmentRequiredCode else { return }
        let path = Self.apiPath(of: url)
        guard !Self.isSignInDoor(path: path) else { return }
        engageMfaEnrollmentHold()
    }

    /// What the server leaves open to a confined `["*"]` token: its own
    /// `openPaths` from `/api/auth/me` when it sent them (#199), else the
    /// built-in list (`isMfaEnrollmentApiPath`). On top, whatever the list
    /// says: every sign-in door, reading the account (the re-check), and
    /// the ways out: signing out, the refresh revoke and deleting a device
    /// row. A plain `/api/auth/refresh` is not open: while the hold applies
    /// it would only be refused again.
    nonisolated static func passesMfaEnrollmentHold(
        path: String,
        method: HTTPMethod = .get,
        body: Data? = nil,
        openPaths: [MfaOpenPath]? = nil
    ) -> Bool {
        let path = apiPath(of: path)
        if isAlwaysOpen(path: path, method: method, body: body) { return true }
        if let openPaths {
            return openPaths.contains { $0.matches(path: path, method: method.rawValue) }
        }
        if confinedOpenPaths.contains(path) { return true }
        if path.hasPrefix("/api/auth/me/mfa/") { return true }
        if path.hasPrefix("/api/devices/"), method == .delete { return true }
        return path == "/api/version" || path.hasPrefix("/api/health")
    }

    /// Never held, whatever list applies: the sign-in doors, `/api/auth/me`
    /// (the gate's re-check), sign-out, the refresh revoke and `DELETE
    /// /api/devices/{id}` (#199, 26.11. 06:22).
    nonisolated static func isAlwaysOpen(path: String, method: HTTPMethod, body: Data?) -> Bool {
        if isSignInDoor(path: path) { return true }
        if path == "/api/auth/me" || path == "/api/auth/logout" { return true }
        if path.hasPrefix("/api/devices/"), path.count > "/api/devices/".count, method == .delete { return true }
        return path == "/api/auth/refresh" && method == .post && isRevoke(body)
    }

    /// `{ refreshToken, revoke: true }`: the sign-out over refresh.
    nonisolated static func isRevoke(_ body: Data?) -> Bool {
        struct Revoke: Decodable { let revoke: Bool? }
        guard let body, let decoded = try? JSONDecoder().decode(Revoke.self, from: body) else { return false }
        return decoded.revoke == true
    }

    /// The routes a confined session may call (server 1.50,
    /// `src/lib/auth/mfa-confinement.ts`, `API_EXACT`).
    nonisolated static let confinedOpenPaths: Set<String> = [
        "/api/auth/me",
        "/api/auth/logout",
        "/api/auth/reproof",
        "/api/auth/oidc/reproof",
        "/api/auth/passkeys",
        "/api/auth/passkey/register-options",
        "/api/auth/passkey/register-verify",
        "/api/auth/me/mfa"
    ]

    /// The pre-auth legs: login, registration, passkey, second-factor verify,
    /// the SSO exchange. They are not the session's routes.
    nonisolated static func isSignInDoor(path: String) -> Bool {
        let path = apiPath(of: path)
        return path.hasPrefix("/api/auth/login")
            || path.hasPrefix("/api/auth/register")
            || path.hasPrefix("/api/auth/passkey/")
            || path.hasPrefix("/api/auth/mfa")
            || path.hasPrefix("/api/auth/oidc")
    }

    /// The `/api/…` part of a path, so a server hosted under a sub-path is
    /// matched the same way; the query is dropped.
    nonisolated static func apiPath(of path: String) -> String {
        let bare = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        guard let range = bare.range(of: "/api/") else { return bare }
        return String(bare[range.lowerBound...])
    }

    nonisolated static func apiPath(of url: URL?) -> String {
        apiPath(of: url?.path ?? "")
    }

    private func currentHoldCredential() -> SHA256Digest? {
        let stored = [KeychainKey.refreshToken, KeychainKey.authToken]
            .lazy
            .compactMap { self.keychain.getString(forKey: $0) }
            .first { !$0.isEmpty }
        return stored.map { SHA256.hash(data: Data($0.utf8)) }
    }
}
