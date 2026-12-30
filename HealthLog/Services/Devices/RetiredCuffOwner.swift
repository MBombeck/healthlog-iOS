import CryptoKit
import Foundation

/// **Whose readings the removed pairing left behind** (#316).
///
/// The pairing never noted an account. Whoever signed in after the update was
/// asked about the values of whoever had used the monitor. So the first launch
/// of a build that knows this, before anyone can sign in, writes down whose
/// they are, and only that account is asked:
///
/// * somebody is signed in, and nobody else signed out last: that account;
/// * nobody is signed in, but the last one to sign out is known: that one;
/// * anything else: not known. Whoever is signed in is then asked whether the
///   monitor was theirs, without a value on the screen, and sees the readings
///   only after a yes.
enum RetiredCuffOwner {
    static let boundKey = "hl.retiredCuff.owner"
    static let notMineKey = "hl.retiredCuff.notMine"
    private static let unknown = "unknown"

    enum Standing: Equatable {
        case own
        case someoneElses
        case unclear
        /// This account said that the monitor was not theirs.
        case declined
    }

    /// At launch, before a sign-in can happen. Decided once; a keychain that
    /// cannot answer (before the first unlock) leaves it to the next launch.
    static func bindAtLaunch(directory: URL, defaults: UserDefaults, keychain: KeychainStoring) {
        guard RetiredCuffStore.hasReadings(in: directory) else {
            defaults.removeObject(forKey: boundKey)
            defaults.removeObject(forKey: notMineKey)
            return
        }
        guard defaults.string(forKey: boundKey) == nil else { return }
        let signedIn = keychain.readData(forKey: KeychainKey.userID)
        let signedOut = keychain.readData(forKey: KeychainKey.lastSessionUserID)
        switch (signedIn, signedOut) {
        case (.unavailable, _), (_, .unavailable):
            return
        case let (.found(user), .missing), let (.missing, .found(user)):
            bind(to: user, defaults: defaults)
        case let (.found(user), .found(last)) where user == last:
            bind(to: user, defaults: defaults)
        case (.found, .found), (.missing, .missing):
            defaults.set(unknown, forKey: boundKey)
        }
    }

    static func standing(of owner: String, defaults: UserDefaults) -> Standing {
        let mine = token(Data(owner.utf8))
        guard let bound = defaults.string(forKey: boundKey) else {
            // Nobody wrote it down before this sign-in: it stays unknown.
            defaults.set(unknown, forKey: boundKey)
            return .unclear
        }
        if bound == mine { return .own }
        if bound != unknown { return .someoneElses }
        return defaults.stringArray(forKey: notMineKey)?.contains(mine) == true ? .declined : .unclear
    }

    /// "The monitor was mine."
    static func claim(by owner: String, defaults: UserDefaults) {
        bind(to: Data(owner.utf8), defaults: defaults)
    }

    /// "Not mine": this account is not asked again, another one may be.
    static func decline(by owner: String, defaults: UserDefaults) {
        defaults.set((defaults.stringArray(forKey: notMineKey) ?? []) + [token(Data(owner.utf8))], forKey: notMineKey)
    }

    /// Another server knows the same person by another id.
    static func forget(defaults: UserDefaults) {
        guard defaults.string(forKey: boundKey) != nil else { return }
        defaults.set(unknown, forKey: boundKey)
    }

    private static func bind(to user: Data, defaults: UserDefaults) {
        defaults.set(token(user), forKey: boundKey)
    }

    private static func token(_ user: Data) -> String {
        SHA256.hash(data: user).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
