import Foundation

// MARK: - The bearer goes only to the origin that issued it

extension APIClient {
    /// Whether the stored credentials may ride a request to `url`.
    ///
    /// Refused (the origin is not the one the tokens were issued by): the
    /// credentials are discarded, the
    /// session that believed in them is ended through the regular 401 cascade,
    /// and the request goes out without a bearer. A request whose *body*
    /// carries the refresh token (``CredentialHostBinding/credentialBodyPaths``)
    /// is not sent at all: it throws `.unauthorized`, which the refresh
    /// classifies as an auth failure.
    ///
    /// **Befund 2 (BUGHUNT-2-AUTH): a stale client discards nothing.** A
    /// client still built for an address the Keychain no longer names (the
    /// intent client of a long-lived process after a server change) is refused
    /// like any other, but the credentials are not its to end: they belong to
    /// the session of the server now configured. It sends without them.
    func admitsStoredCredentials(to url: URL, path: String) throws -> Bool {
        if CredentialHostBinding.admits(url, keychain: keychain) { return true }
        if isStaleForStoredServer {
            HLLog.security.error("Stored credentials refused for a client of a previous server address; kept.")
            if CredentialHostBinding.credentialBodyPaths.contains(path) {
                throw HLError.unauthorized
            }
            return false
        }
        let hadSession = keychain.getString(forKey: KeychainKey.userID) != nil
        CredentialHostBinding.discardCredentials(keychain: keychain)
        HLLog.security.error("Stored credentials refused for this origin and discarded.")
        if hadSession, let onUnauthorized {
            Task { await onUnauthorized() }
        }
        if CredentialHostBinding.credentialBodyPaths.contains(path) {
            throw HLError.unauthorized
        }
        return false
    }
}

extension APIClient {
    /// Whether the Keychain names a server address of another origin than
    /// the one this client was built for. No stored address (a build with
    /// `HLBaseURL`, a test) is never stale.
    var isStaleForStoredServer: Bool {
        guard let stored = keychain.getString(forKey: KeychainKey.serverURL)?.nilIfEmpty,
              let storedOrigin = CredentialHostBinding.origin(of: URL(string: stored)) else { return false }
        return storedOrigin != CredentialHostBinding.origin(of: environment.baseURL)
    }
}

extension AuthService {
    /// The base URL the next request goes to, read BEFORE the request is sent:
    /// the tokens it returns belong to that origin (`CredentialHostBinding`).
    func credentialIssuer() async -> URL? {
        if let client = api as? APIClient { return await client.environment.baseURL }
        return AppEnvironment.currentBaseURL(keychain: keychain)
    }
}
