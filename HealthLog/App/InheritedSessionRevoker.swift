import Foundation

/// The sign-in a deleted app left behind: its server, its refresh token and
/// the device id both are bound to.
///
/// iOS keeps the Keychain across a deletion. The fresh-install guard removes
/// the inherited server address, but the server still counts that refresh
/// token as a live sign-in on this device, and answers the next account's
/// registration with `409 devices.register.signed_in_elsewhere` until the
/// token is revoked or runs out (contract 1.49.0, part 1, 1.3).
struct InheritedSession: Equatable, Sendable {
    let serverURL: URL
    let refreshToken: String
    let deviceID: String?
    let accessHeaders: [ServerAccessHeader]

    /// The credentials that go with the inherited server address.
    static let credentialKeys = [
        KeychainKey.refreshToken,
        KeychainKey.refreshTokenExpiresAt,
        KeychainKey.refreshTokenExpiryStalled,
        KeychainKey.authToken,
        KeychainKey.accessTokenExpiresAt,
        KeychainKey.credentialHostFingerprint
    ]

    /// `nil` unless the Keychain holds both an https server address and a
    /// refresh token.
    init?(keychain: KeychainStoring) {
        guard let address = keychain.getString(forKey: KeychainKey.serverURL)?.nilIfEmpty,
              let url = URL(string: address), url.scheme == "https", url.host != nil,
              let token = keychain.getString(forKey: KeychainKey.refreshToken)?.nilIfEmpty else { return nil }
        serverURL = url
        refreshToken = token
        deviceID = keychain.getString(forKey: KeychainKey.deviceID)?.nilIfEmpty
        accessHeaders = ServerAccessHeaders.load(keychain: keychain)
    }

    /// `POST /api/auth/refresh { refreshToken, revoke: true }`, the same call
    /// a sign-out makes.
    func revokeRequest() -> URLRequest? {
        struct Body: Encodable {
            let refreshToken: String
            let revoke = true
        }
        guard let body = try? JSONEncoder().encode(Body(refreshToken: refreshToken)) else { return nil }
        var request = URLRequest(url: serverURL.appendingPathComponent("api/auth/refresh"))
        request.httpMethod = "POST"
        request.httpBody = body
        request.timeoutInterval = 15
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let deviceID { request.setValue(deviceID, forHTTPHeaderField: "X-Device-Id") }
        ServerAccessHeaders.apply(accessHeaders, to: &request)
        return request
    }
}

/// Revokes an ``InheritedSession`` at its server, best effort: the launch
/// never waits for it, and the token is gone from the device either way.
enum InheritedSessionRevoker {
    /// The pauses before the second and third try; only a network failure is
    /// tried again, any answer of the server ends it.
    static let retryPauses: [Duration] = [.seconds(5), .seconds(30)]

    static func revoke(_ session: InheritedSession) {
        guard let request = session.revokeRequest() else { return }
        Task.detached(priority: .utility) {
            let urlSession = URLSession(configuration: DemoMode.guarded(.ephemeral))
            defer { urlSession.finishTasksAndInvalidate() }
            for pause in [Duration.zero] + retryPauses {
                try? await Task.sleep(for: pause)
                if await (try? urlSession.data(for: request)) != nil { return }
            }
        }
    }
}
