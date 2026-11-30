import CryptoKit
import Foundation

/// **A Live Activity token goes again on the server's "no" at most once per
/// token and day.**
///
/// With `push.live-activity-token-state` the server says whether it holds a
/// token, and a "no" sends the token again. A server that keeps saying "no"
/// (a token the relay does not take, a row that never keeps it) made that a
/// loop: every `/me` reading, so every foreground, posted the registration
/// once more. The answer to the same question about the same token is asked
/// for once a day; a new token is another question and goes at once.
///
/// Keeps a hash of the token, never the token.
struct LiveActivityResendBrake {
    static let interval: TimeInterval = 24 * 60 * 60

    let defaults: UserDefaults
    /// The defaults key this brake's two values hang off.
    let key: String

    private var tokenKey: String {
        key + ".token"
    }

    private var atKey: String {
        key + ".at"
    }

    static func tag(of token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether today's resend of exactly this token has gone out. A clock
    /// that went back does not hold a token back.
    func isSpent(token: String, now: Date) -> Bool {
        guard defaults.string(forKey: tokenKey) == Self.tag(of: token),
              let at = defaults.object(forKey: atKey) as? Double else { return false }
        let age = now.timeIntervalSince1970 - at
        return age >= 0 && age < Self.interval
    }

    func note(token: String, now: Date) {
        defaults.set(Self.tag(of: token), forKey: tokenKey)
        defaults.set(now.timeIntervalSince1970, forKey: atKey)
    }

    /// Spends the day's resend of this token; `false` when it is spent.
    func take(token: String, now: Date) -> Bool {
        guard !isSpent(token: token, now: now) else { return false }
        note(token: token, now: now)
        return true
    }
}
