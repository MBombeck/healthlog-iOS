import Foundation

/// Whether, and by when, the signed-in account must enrol a second factor.
///
/// Server 1.50 publishes it in `GET /api/auth/me` as
/// `mfaEnrollment: { state: none | grace | required, dueAt }`
/// (`src/lib/auth/mfa-enrollment.ts`, `MfaEnrollmentState`).
public enum MfaEnrollmentStatus: Sendable, Equatable {
    /// No policy covers the account, or it already has a factor.
    case none
    /// A policy covers the account and its deadline is still ahead. The
    /// account works as before; the app asks once, quietly, with the date.
    case grace(dueAt: Date?)
    /// The due date has passed: a new sign-in is refused until a factor
    /// exists. The session itself keeps working (server 1.50), so the app
    /// shows a notice; the gate rises only on an actual refusal.
    case required
    /// The server answered with a `state` this build does not know (or an
    /// `mfaEnrollment` it cannot read). No answer: it lowers nothing and
    /// raises nothing; gate, hold and notice stay as they were.
    case unknown

    public var isRequired: Bool {
        self == .required
    }

    /// The deadline while the grace period runs, `nil` otherwise.
    public var graceDueAt: Date? {
        if case let .grace(dueAt) = self { return dueAt }
        return nil
    }
}

/// One read of the enrolment state with what the notice shows beside it.
///
/// A read never holds the client. Server 1.50 keeps a sign-in token working
/// after the due date (`required` only means a NEW sign-in is refused, issue
/// 26.11.); only an actual `403
/// auth.mfa.enrollment_required` on refresh or a route raises the hold and
/// the gate (`APIClient+MfaEnrollmentHold`), which is what 1.51 will send.
public struct MfaEnrollmentReading: Sendable, Equatable {
    public let status: MfaEnrollmentStatus
    /// The deadline that has passed, when the server named it with
    /// `state: required` (server 1.50).
    public let requiredSinceDueAt: Date?
    /// #199: `mfaEnrollment.openPaths`, the routes a confined session
    /// may call; `nil` when the answer carried none.
    public let openPaths: [MfaOpenPath]?

    public init(status: MfaEnrollmentStatus, requiredSinceDueAt: Date? = nil, openPaths: [MfaOpenPath]? = nil) {
        self.status = status
        self.requiredSinceDueAt = requiredSinceDueAt
        self.openPaths = openPaths
    }
}

/// Thin projection of `GET /api/auth/me`: only the forced-MFA-enrolment
/// signal. Decoupled from `UserProfile` so an unrelated `/me` schema change
/// cannot break the gate, mirroring `AuthMeDisclaimer` / `AuthMeModules`.
///
/// Two shapes are read:
/// - `mfaEnrollment: { state, dueAt }`, server 1.50 and later. Authoritative.
/// - `mfaEnrollmentRequired: Bool`, a field this build once expected and no
///   server shipped. Still honoured if one ever does, behind the object.
///
/// Both decode leniently, so a schema surprise never fails the whole read. An
/// absent (or `null`) `mfaEnrollment` falls back to the 1.49 cookie header; one
/// that is there but unreadable is ``MfaEnrollmentStatus/unknown``.
public struct AuthMeMfaEnrollment: Decodable, Sendable, Equatable {
    public struct Enrollment: Decodable, Sendable, Equatable {
        public let state: String?
        public let dueAt: Date?
        /// #199 (server 1.50): `[{ path, match, methods }]`, read
        /// leniently; `nil` when absent or not a list.
        public let openPaths: [MfaOpenPath]?

        public init(state: String?, dueAt: Date?, openPaths: [MfaOpenPath]? = nil) {
            self.state = state
            self.dueAt = dueAt
            self.openPaths = openPaths
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            dueAt = try? c.decodeIfPresent(Date.self, forKey: .dueAt)
            openPaths = MfaOpenPath.lossy(try? c.decodeIfPresent([MfaOpenPath.LossyEntry].self, forKey: .openPaths))
        }

        private enum CodingKeys: String, CodingKey {
            case state
            case dueAt
            case openPaths
        }
    }

    public let mfaEnrollment: Enrollment?
    public let mfaEnrollmentRequired: Bool?
    /// The body carries a non-null `mfaEnrollment` that is no object: a
    /// server that speaks of the policy in a shape this build cannot read.
    public let hasUnreadableEnrollment: Bool

    public init(mfaEnrollment: Enrollment? = nil, mfaEnrollmentRequired: Bool? = nil) {
        self.mfaEnrollment = mfaEnrollment
        self.mfaEnrollmentRequired = mfaEnrollmentRequired
        hasUnreadableEnrollment = false
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enrollment = try? c.decodeIfPresent(Enrollment.self, forKey: .mfaEnrollment)
        mfaEnrollment = enrollment
        mfaEnrollmentRequired = try? c.decodeIfPresent(Bool.self, forKey: .mfaEnrollmentRequired)
        let isNull = (try? c.decodeNil(forKey: .mfaEnrollment)) ?? true
        hasUnreadableEnrollment = enrollment == nil && c.contains(.mfaEnrollment) && !isNull
    }

    private enum CodingKeys: String, CodingKey {
        case mfaEnrollment
        case mfaEnrollmentRequired
    }

    /// The server's answer, `nil` when the body says nothing (server 1.49
    /// and older). An unknown `state` is no answer either: the gate stays
    /// down rather than guess.
    public var status: MfaEnrollmentStatus? {
        if let enrollment = mfaEnrollment, let state = enrollment.state {
            switch state {
            case "none": return MfaEnrollmentStatus.none
            case "grace": return .grace(dueAt: enrollment.dueAt)
            case "required": return .required
            default: return nil
            }
        }
        if let required = mfaEnrollmentRequired {
            return required ? .required : MfaEnrollmentStatus.none
        }
        return nil
    }

    /// The reading the 1.50 body gives, `nil` when it says nothing (server
    /// 1.49: the hint cookie answers). A body that does speak of the policy,
    /// with a `state` this build does not know or in a shape it cannot read,
    /// is ``MfaEnrollmentStatus/unknown``: it must not fall through to the
    /// cookie, whose absence would read as "not required" and take the gate
    /// down under a hold that still stands.
    public var reading: MfaEnrollmentReading? {
        guard let status else {
            guard mfaEnrollment != nil || hasUnreadableEnrollment else { return nil }
            return MfaEnrollmentReading(status: .unknown, openPaths: mfaEnrollment?.openPaths)
        }
        let fromObject = mfaEnrollment?.state == "required"
        return MfaEnrollmentReading(
            status: status,
            requiredSinceDueAt: fromObject ? mfaEnrollment?.dueAt : nil,
            openPaths: mfaEnrollment?.openPaths
        )
    }
}

/// Resolves whether the signed-in account must enrol a second factor before the
/// app is usable (parity item 2.3, web ref `src/app/enroll-mfa/page.tsx:22-64`).
///
/// **Server 1.50 and later:** `mfaEnrollment.state` from the body of
/// `/api/auth/me` decides, including the grace period the app announces.
///
/// **Server 1.49 and older** publish the requirement only as the UX-hint
/// cookie (`hl_mfa_enroll=required`, `src/lib/auth/mfa-enrollment.ts`) that
/// `/api/auth/me` sets or clears on every read. The API client keeps no
/// cookies any more (Befund 1, `APIClient.disableCookies`), so the hint is read
/// from the `Set-Cookie` header of that one `/me` answer, never stored and never
/// sent back. A read without the header means "not required"; the server
/// writes the header on every `/me`, so this is the same answer the jar gave.
///
/// **Known limits, deliberately accepted:**
/// - It is a UX hint, not a wall, on web too; the server enforces the real
///   policy on its own surfaces.
/// - A plain-HTTP self-hosted 1.49 instance marks the cookie `Secure`;
///   `HTTPCookie` still parses the header, so the gate works there as well.
///
/// **Fail-open by construction.** Every unresolved case (no field, no header,
/// a network error) yields "not required". A gate that guesses "required"
/// would lock a user out of a perfectly healthy account.
public actor MfaEnrollmentRepository {
    /// Name of the server's UX-hint cookie.
    public static let enrollCookieName = "hl_mfa_enroll"
    /// The only value that means "enrolment pending".
    public static let enrollCookiePendingValue = "required"

    private let api: APIClientProtocol

    public init(api: APIClientProtocol) {
        self.api = api
    }

    /// Resolve the state. One `/me` read, shared with every other reader of
    /// the route through the client's snapshot (`APIClient+AuthMeSnapshot`).
    public func fetchEnrollment() async throws -> MfaEnrollmentStatus {
        try await fetchEnrollmentReading().status
    }

    /// The state with the passed deadline.
    public func fetchEnrollmentReading() async throws -> MfaEnrollmentReading {
        let req: APIRequest<Data> = .get("/api/auth/me")
        let (data, response) = try await api.download(req)
        if let reading = Self.projection(from: data)?.reading {
            return reading
        }
        return MfaEnrollmentReading(status: Self.enrollmentStatus(fromSetCookieOf: response))
    }

    /// Only the gate's question: must the account enrol now?
    public func fetchEnrollmentRequired() async throws -> Bool {
        try await fetchEnrollment().isRequired
    }

    /// The enveloped body first (`{ data: { … } }`), the bare one second.
    nonisolated static func projection(from data: Data) -> AuthMeMfaEnrollment? {
        let decoder = JSONDecoder.hlDefault
        if let envelope = try? decoder.decode(APIEnvelope<AuthMeMfaEnrollment>.self, from: data),
           let payload = envelope.data
        {
            return payload
        }
        return try? decoder.decode(AuthMeMfaEnrollment.self, from: data)
    }

    /// Server 1.49: the hint cookie in this one answer's `Set-Cookie` header.
    nonisolated static func enrollmentStatus(fromSetCookieOf response: HTTPURLResponse) -> MfaEnrollmentStatus {
        guard let url = response.url else { return .none }
        var fields: [String: String] = [:]
        for (name, value) in response.allHeaderFields {
            if let name = name as? String, let value = value as? String {
                fields[name] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        return isEnrollmentPending(cookies: cookies) ? .required : .none
    }

    /// Pure decision over a set of cookies.
    ///
    /// Requires an exact match on both name and value: any other value (a
    /// cleared cookie is emitted as an empty/expired one) means "not pending".
    public nonisolated static func isEnrollmentPending(cookies: [HTTPCookie]) -> Bool {
        cookies.contains { $0.name == enrollCookieName && $0.value == enrollCookiePendingValue }
    }
}
