import Foundation

/// **What one Apple Health switch was for one account (HealthLog #1741).**
///
/// The mood, medication and ECG switches are device-local prefs, and every
/// sign-out forces them off so that another account on this device inherits
/// nothing. Before this memory, the same account signing in again found them
/// off as well, and nothing told the person: medications quietly stopped
/// mirroring after a session the server had ended.
///
/// The memory holds one key per switch and owner, where the owner is the
/// server's origin fingerprint plus the user id. A sign-out leaves it alone;
/// a sign-in of the same owner turns the switch back on, a different owner
/// (another account, or the same id on another server) finds no key and the
/// switch stays off. Deleting the account removes the key.
@MainActor
final class HealthSyncSwitchMemory {
    static let keyPrefix = "hl.healthSync.remembered."

    private let prefKey: String
    private let defaults: UserDefaults
    private let keychain: KeychainStoring?
    /// The owner the memory was last resolved for. An account deletion wipes
    /// the keychain before the cascade runs, so this is how it still finds
    /// the key it has to remove.
    private var lastOwner: String?

    init(prefKey: String, defaults: UserDefaults, keychain: KeychainStoring?) {
        self.prefKey = prefKey
        self.defaults = defaults
        self.keychain = keychain
    }

    /// The owner token for the signed-in account, `nil` without a user id.
    static func ownerToken(keychain: KeychainStoring?) -> String? {
        guard let keychain,
              let user = keychain.getString(forKey: KeychainKey.userID)?
              .trimmingCharacters(in: .whitespacesAndNewlines),
              !user.isEmpty else { return nil }
        let host = keychain.getString(forKey: KeychainKey.credentialHostFingerprint)
            .flatMap { $0.isEmpty ? nil : String($0.prefix(32)) } ?? "nohost"
        return host + "." + HealthKitBackfillWindowStore.partitionToken(for: user)
    }

    func key(owner: String) -> String {
        Self.keyPrefix + prefKey + "." + owner
    }

    private func currentOwner() -> String? {
        let owner = Self.ownerToken(keychain: keychain)
        if let owner { lastOwner = owner }
        return owner
    }

    /// Records the switch for the signed-in account. Off removes the key.
    func remember(_ on: Bool) {
        guard let owner = currentOwner() else { return }
        if on {
            defaults.set(true, forKey: key(owner: owner))
        } else {
            defaults.removeObject(forKey: key(owner: owner))
        }
    }

    /// Whether the signed-in account had the switch on.
    func recallsOn() -> Bool {
        guard let owner = currentOwner() else { return false }
        return defaults.bool(forKey: key(owner: owner))
    }

    /// The leaving account's key goes (account deletion). When no owner was
    /// ever resolved, every key of this switch goes, because a stale one
    /// could not be reached any more.
    func forgetLeavingAccount() {
        if let owner = currentOwner() ?? lastOwner {
            defaults.removeObject(forKey: key(owner: owner))
        } else {
            let prefix = Self.keyPrefix + prefKey + "."
            for stored in defaults.dictionaryRepresentation().keys where stored.hasPrefix(prefix) {
                defaults.removeObject(forKey: stored)
            }
        }
        lastOwner = nil
    }
}
