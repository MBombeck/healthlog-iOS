import CryptoKit
import Foundation

/// **Which server a stored session belongs to.**
///
/// A bearer and a refresh token are valid for exactly one server: the one
/// that issued them. Before this binding the Keychain held the tokens without
/// any record of their issuer, and `APIClient` attached the bearer to every
/// request for whatever base URL was configured at the time. A server change
/// that left the tokens in place (the sign-in screen's address step did) and a
/// cold launch that then resolved the new address sent the old server's bearer
/// to the new one.
///
/// The binding stores a SHA-256 fingerprint of the issuing origin
/// (`scheme://host[:port]`) next to the tokens, under the same Keychain
/// accessibility, and ``admits(_:keychain:)`` refuses credentials for any
/// other origin. Like ``KeychainKey/serverURLExplicitHostFingerprint`` it keeps
/// the host itself out of the store.
///
/// **Update path.** Installations from before this binding hold a session and
/// no fingerprint. A session that is complete (token *and* user id) adopts the
/// origin it is used against the first time, so nobody is signed out by the
/// update. A token without a user id is not a session the app can resume and
/// never adopts an origin; `AuthStore.bootstrap()` discards it at launch.
enum CredentialHostBinding {
    /// The request paths whose body carries the refresh token. Stripping the
    /// `Authorization` header is not enough for these, so a refused origin
    /// fails them before anything is sent.
    static let credentialBodyPaths: Set<String> = ["/api/auth/refresh", "/api/auth/logout"]

    /// The keys that make up the stored session credentials, binding included.
    /// The user id is deliberately not part of it: the 401 cascade reads it to
    /// clean up the account that leaves.
    static let credentialKeys: [String] = [
        KeychainKey.authToken,
        KeychainKey.refreshToken,
        KeychainKey.refreshTokenExpiresAt,
        KeychainKey.refreshTokenExpiryStalled,
        KeychainKey.accessTokenExpiresAt,
        KeychainKey.credentialHostFingerprint
    ]

    /// `scheme://host[:port]`, lowercased. `nil` for a URL without a host.
    static func origin(of url: URL?) -> String? {
        guard let url, let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let scheme = url.scheme?.lowercased() ?? "https"
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    /// The stored form of `url`'s origin.
    static func fingerprint(of url: URL?) -> String? {
        guard let origin = origin(of: url) else { return nil }
        return SHA256.hash(data: Data(origin.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Whether the stored credentials may be sent to `url`.
    ///
    /// Nothing stored means nothing to protect. A stored binding admits its
    /// own origin only. An unbound complete session adopts `url` (the update
    /// path). An unbound token without a user id binds nothing and keeps the
    /// pre-binding behaviour until `bootstrap()` discards it.
    static func admits(_ url: URL, keychain: KeychainStoring) -> Bool {
        let hasCredential = keychain.getString(forKey: KeychainKey.authToken) != nil
            || keychain.getString(forKey: KeychainKey.refreshToken) != nil
        guard hasCredential else { return true }
        guard let current = fingerprint(of: url) else { return false }
        guard let stored = keychain.getString(forKey: KeychainKey.credentialHostFingerprint) else {
            guard keychain.getString(forKey: KeychainKey.userID) != nil else { return true }
            do {
                try keychain.setString(current, forKey: KeychainKey.credentialHostFingerprint)
            } catch {
                // An unwritable binding still admits this launch's origin; the
                // next request tries the write again.
                HLLog.security.error("Credential host binding could not be stored.")
            }
            return true
        }
        return stored == current
    }

    /// Removes the stored credentials and their binding. Best-effort per key.
    static func discardCredentials(keychain: KeychainStoring) {
        for key in credentialKeys {
            try? keychain.remove(forKey: key)
        }
    }
}
