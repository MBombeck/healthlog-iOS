import Foundation

// Registration: the status probe and the register body. Foundation only.

/// `GET /api/auth/registration-status`, the two answers onboarding acts on.
///
/// `setupRequired` arrived with server 1.50: an instance without an account
/// creates its first one (the admin) only with the setup token from the
/// server log or `SETUP_TOKEN` (`src/lib/auth/setup-token.ts`). Older servers
/// omit the key, which reads as `false`: the app then asks for no token.
public struct RegistrationStatus: Decodable, Sendable, Equatable {
    public let registrationEnabled: Bool
    public let setupRequired: Bool

    public init(registrationEnabled: Bool, setupRequired: Bool = false) {
        self.registrationEnabled = registrationEnabled
        self.setupRequired = setupRequired
    }

    /// The probe failed: registration assumed open (the register call names
    /// the real reason), no setup token asked for.
    public static let unknown = RegistrationStatus(registrationEnabled: true)

    private enum CodingKeys: String, CodingKey {
        case registrationEnabled, setupRequired
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        registrationEnabled = try c.decode(Bool.self, forKey: .registrationEnabled)
        setupRequired = (try? c.decodeIfPresent(Bool.self, forKey: .setupRequired)) ?? false
    }
}

/// The body of `POST /api/auth/register` (`registerSchema`). The optional
/// tokens are left out when absent: `inviteToken` for a closed instance,
/// `setupToken` for the first account on a 1.50 server.
struct RegisterRequestBody: Encodable, Equatable {
    let email: String
    let username: String
    let password: String
    let timezone: String
    let inviteToken: String?
    let setupToken: String?
}

public extension AuthService {
    /// Probe `GET /api/auth/registration-status`. Un-authenticated, safe
    /// before any login attempt. Failure → ``RegistrationStatus/unknown``.
    func registrationStatus() async -> RegistrationStatus {
        let req: APIRequest<RegistrationStatus> = APIRequest(
            method: .get,
            path: "/api/auth/registration-status",
            maxRetries: 0,
            failFast: true // Onboarding pre-flight, fail fast on no connectivity.
        )
        do {
            return try await api.send(req)
        } catch {
            return .unknown
        }
    }
}
