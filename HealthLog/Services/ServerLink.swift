import Foundation

/// A pasted or scanned link, reduced to what the server step needs: the
/// server's address and, from an invite link, the token.
///
/// The web hands out `https://<server>/auth/register?invite=hlv_…` and
/// `https://<server>/invite/hlv_…`; people also copy whatever page of their
/// server they have open. The address is the origin in every case (a HealthLog
/// server never lives under a path), and it still goes through the
/// reachability check and the confirmation like a typed one.
///
/// The token is a secret: it is held in memory, never logged, and only ever
/// used against the server it came with (``inviteToken(forConfirmed:)``).
struct ServerLink: Equatable, Sendable {
    /// Scheme, host and port, nothing else.
    let address: String
    /// The invite token, or `nil` for a plain address or a damaged token.
    let inviteToken: String?

    init(address: String, inviteToken: String? = nil) {
        self.address = address
        self.inviteToken = inviteToken
    }

    /// Reads `raw`. Stricter than the address field: https in every build,
    /// no other scheme and no user name in front of the host, because nobody
    /// proofread this text.
    ///
    /// - Throws: `AppEnvironment.URLValidationError`, so the step shows the
    ///   sentences it already has.
    init(parsing raw: String) throws {
        let candidate = try Self.candidate(in: raw)
        let url = try AppEnvironment.validate(serverURLString: candidate)
        guard url.scheme?.lowercased() == "https" else { throw AppEnvironment.URLValidationError.insecureScheme }
        guard url.user == nil, url.password == nil else { throw AppEnvironment.URLValidationError.malformed }
        guard let origin = Self.origin(of: url) else { throw AppEnvironment.URLValidationError.missingHost }
        address = origin
        inviteToken = if case let .invite(token)? = DeepLinkRoute.universalLink(url, expectedHost: url.host) {
            token
        } else {
            nil
        }
    }

    /// The token, if `url` is the server this link named. A user who goes back
    /// and types another address does not carry the invite over to it.
    func inviteToken(forConfirmed url: URL) -> String? {
        Self.origin(of: url) == address ? inviteToken : nil
    }

    /// The link in `raw`: the first https link of a shared message, else the
    /// whole text. The scheme is lowercased, since a QR code may be written in
    /// capitals throughout.
    private static func candidate(in raw: String) throws -> String {
        let words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { throw AppEnvironment.URLValidationError.empty }
        let linked = words.first { $0.lowercased().hasPrefix("https://") }
        // Several words without a link are prose, not an address.
        guard let candidate = linked ?? (words.count == 1 ? first : nil) else {
            throw AppEnvironment.URLValidationError.malformed
        }
        guard let separator = candidate.range(of: "://") else { return candidate }
        let scheme = candidate[..<separator.lowerBound].lowercased()
        guard scheme == "https" else { throw AppEnvironment.URLValidationError.insecureScheme }
        return scheme + candidate[separator.lowerBound...]
    }

    /// Lowercased scheme and host, with the port when one is written.
    private static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host
        if let port = url.port, !(scheme == "https" && port == 443) { parts.port = port }
        return parts.string
    }
}
