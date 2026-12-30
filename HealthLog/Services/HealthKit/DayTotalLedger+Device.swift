import Foundation

public extension DayTotalLedger {
    /// The app's ledger, bound to the marker the HealthKit anchors are bound to
    /// (``HealthKitAnchorDeviceBinding``, set at launch).
    ///
    /// It starts empty after an update as well. Earlier builds noted what they
    /// sent in the defaults and in the day-total cache, and neither names its
    /// device: on a phone set up from another one they would pass for its own.
    static let shared = DayTotalLedger(
        directory: standardDirectory,
        deviceMark: { deviceMark(keychain: KeychainStore()) }
    )
}

extension DayTotalLedger {
    /// This device's marker, `nil` while the keychain has none or is sealed.
    static func deviceMark(keychain: KeychainStoring) -> String? {
        guard case let .found(data) = keychain.readData(forKey: HealthKitAnchorDeviceBinding.keychainKey) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
