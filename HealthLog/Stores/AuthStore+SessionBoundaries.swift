import Foundation

// MARK: - BUGHUNT-2-AUTH: what the session tells the person at its edges

extension AuthStore {
    /// Befund 9: whether the Keychain cannot be read yet (before the first
    /// unlock after a restart). Reading that as "no session" showed the
    /// sign-in screen over a session that was there; `bootstrap()` leaves the
    /// phase `.unknown` instead, and the retry on `protectedDataDidBecome
    /// Available` (`HealthLogApp+LaunchSession`) or the next bootstrap takes
    /// the session over once it can be read.
    func keychainIsSealed() -> Bool {
        guard case .unavailable = keychain.readData(forKey: KeychainKey.authToken) else { return false }
        HLLog.auth.notice("bootstrap: Keychain not readable yet, session left undecided")
        return true
    }

    /// Befund 7: when the session ends for good within the next fourteen days,
    /// that instant (see ``AuthService/sessionEndingSoon(keychain:now:)``).
    public func sessionEndingSoon(now: Date = .now) -> Date? {
        AuthService.sessionEndingSoon(keychain: keychain, now: now)
    }

    /// A failed SSO token exchange. Befund 6: the second-factor refusal shows
    /// the sentence every sign-in door shows. Anything else (a consumed,
    /// expired or mismatched code, one generic 401) is a login failure:
    /// surface it, never a web page. The code, verifier and token never appear
    /// in any log line.
    func failSSOTokenExchange(_ error: any Error, for attempt: AuthAttempt) {
        if case .mfaEnrollmentRequired = error as? HLError {
            failAttempt(.mfaEnrollmentRequired, for: attempt)
            return
        }
        failAttempt(.unknown(String(localized: "onboarding.sso.exchangeFailed")), for: attempt)
        HLLog.auth.error(
            "SSO token exchange failed: \(LogSanitizer.redact(String(describing: error)), privacy: .public)"
        )
    }
}
