import Foundation

/// **Whether HealthKit may be read at all for the signed-in account.**
///
/// The answer is the account's Apple Health sheet: once it has been answered
/// (granted, partly granted or declined), reading is allowed and HealthKit
/// itself filters what it hands back. Before that, every observer, anchored
/// query, statistics query and backfill fails with "Authorization not
/// determined"; beta-day (build 328) logged hundreds of them for an account
/// that never connected Apple Health. So nothing reads until the sheet ran.
///
/// The marker is the one `HKReadinessStore` keeps per account
/// (`hl.healthkit.requestedAt.<user>`), set by every sheet the app shows.
///
/// **The marker is bookkeeping, and bookkeeping gets lost.** An installation
/// that answered the sheet before the marker existed, or while the account id
/// in the Keychain was blank (b266 to b268 wrote the marker under
/// `_anonymous`, see `AuthService+IdentityRecovery`), has no marker under its
/// account. Without a way back such an installation reads nothing at all. So
/// the marker heals itself from proof that belongs to the account:
///
/// - this account has left traces only an answered sheet makes possible
///   (``hasAccountEvidence(userID:defaults:)``),
/// - a marker lies under `_anonymous`.
///
/// Apple Health's own answer (a granted write type, the system calling the
/// sheet answered) is the app's on this device and proves nothing for an
/// account: a second account must never start reading without its own step.
/// `HKReadinessStore+MarkerHealing` holds the rule. A fresh installation has
/// no proof and reads nothing until its sheet ran.
enum HealthKitReadPermission {
    /// `true` once the account's Apple Health sheet has been answered.
    /// Never while the demonstration runs: it reads nothing from Apple Health.
    nonisolated static func isGranted(userID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard !DemoMode.isActive else { return false }
        return defaults.bool(forKey: HKReadinessStore.requestedKey(for: userID))
    }

    /// The same question for the account the keychain holds now.
    nonisolated static func isGranted(keychain: KeychainStoring, defaults: UserDefaults = .standard) -> Bool {
        isGranted(userID: keychain.getString(forKey: KeychainKey.userID), defaults: defaults)
    }

    /// Records that the account's sheet was answered. The facade's main
    /// authorization request calls it as soon as the sheet returns, before any
    /// importer is asked to start.
    nonisolated static func noteAnswered(userID: String?, defaults: UserDefaults = .standard) {
        guard !DemoMode.isActive else { return }
        defaults.set(true, forKey: HKReadinessStore.requestedKey(for: userID))
    }

    // MARK: - A new phone

    /// The account answered the sheet, but on the phone the backup came from.
    /// Kept apart from the marker: this phone reads once its own Apple Health
    /// calls the sheet answered (``HKReadinessStore/healRequestedMarker()``) or
    /// the person went through it here.
    nonisolated static let answeredElsewhereKeyPrefix = "hl.healthkit.requestedElsewhere."

    nonisolated static func moveToNewDevice(key: String, defaults: UserDefaults) {
        let token = String(key.dropFirst(HKReadinessStore.requestedKeyPrefix.count))
        if defaults.bool(forKey: key), token != anonymousToken {
            defaults.set(true, forKey: answeredElsewhereKeyPrefix + token)
        }
        defaults.removeObject(forKey: key)
    }

    nonisolated static func wasAnsweredElsewhere(userID: String?, defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: answeredElsewhereKeyPrefix + HKReadinessStore.partitionToken(for: userID))
    }

    // MARK: - Self-healing

    /// Per-account cursor keys only a successful HealthKit read writes: the
    /// sample anchors of the pre-Spezi pipeline (`…<user>.<type>`), the
    /// workout anchor and the ECG anchor. Pinned against their owners by
    /// `HealthKitReadMarkerHealingTests`.
    nonisolated static let sampleAnchorKeyPrefix = "hl.healthkit.anchor."
    nonisolated static let workoutAnchorKeyPrefix = "hl.workout.hk.anchor."
    nonisolated static let ecgAnchorKeyPrefix = "hl.ecg.hk.anchor."

    /// Whether this account has left traces that only an answered sheet makes
    /// possible: a batch that reached the server (`lastSyncedAt`), or an
    /// anchor a HealthKit query handed back. Before the sheet every such query
    /// fails, so none of these keys can exist for an account that was never
    /// asked. The anonymous partition is no account and proves nothing here.
    nonisolated static func hasAccountEvidence(userID: String?, defaults: UserDefaults = .standard) -> Bool {
        let token = HKReadinessStore.partitionToken(for: userID)
        guard token != anonymousToken else { return false }
        if defaults.double(forKey: HKReadinessStore.lastSyncedKey(for: userID)) > 0 { return true }
        if defaults.object(forKey: workoutAnchorKeyPrefix + token) != nil { return true }
        if defaults.object(forKey: ecgAnchorKeyPrefix + token) != nil { return true }
        let samplePrefix = sampleAnchorKeyPrefix + token + "."
        return defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(samplePrefix) }
    }

    /// Whether a marker lies under `_anonymous` while an account is signed in:
    /// the sheet was answered while the Keychain held no account id.
    nonisolated static func hasAnonymousMarker(userID: String?, defaults: UserDefaults = .standard) -> Bool {
        guard HKReadinessStore.partitionToken(for: userID) != anonymousToken else { return false }
        return defaults.bool(forKey: HKReadinessStore.requestedKey(for: nil))
    }

    /// The anonymous marker has been handed to the signed-in account. It goes,
    /// so the next account on this device is asked for itself.
    nonisolated static func retireAnonymousMarker(userID: String?, defaults: UserDefaults = .standard) {
        guard HKReadinessStore.partitionToken(for: userID) != anonymousToken else { return }
        defaults.removeObject(forKey: HKReadinessStore.requestedKey(for: nil))
    }

    private nonisolated static var anonymousToken: String {
        HKReadinessStore.partitionToken(for: nil)
    }

    /// A provider for a service built before any account is known: asks the
    /// keychain at every read.
    nonisolated static func provider(keychain: KeychainStoring) -> @Sendable () -> Bool {
        { isGranted(keychain: keychain) }
    }

    /// Thrown by a read asked for before the sheet was answered, so a caller
    /// counts the window as unread (and reads it again later) instead of done.
    struct NotAnswered: Error, Equatable {}
}
