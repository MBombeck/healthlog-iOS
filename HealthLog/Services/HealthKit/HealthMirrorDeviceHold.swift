import Foundation

/// **A phone that is still filling up is not asked what it lacks.**
///
/// The mirror writes a reading into Apple Health when no copy of it is there.
/// On a new phone, or one set up from a backup, "not there" may only mean "not
/// yet": iCloud brings the copies the old phone wrote over hours or days, and
/// Health then shows the reading twice. HealthKit has no sign for being
/// complete, so only time helps.
///
/// Since when this phone holds the app's Health data is written on the device
/// marker (``HealthKitAnchorDeviceBinding``): an item that never leaves the
/// phone, with the date it was made. For ``settleTime`` after that nothing
/// recorded before it is mirrored; what is recorded from then on cannot have a
/// copy on its way.
struct HealthMirrorDeviceHold: Equatable, Sendable {
    static let settleTime: TimeInterval = 7 * 24 * 60 * 60

    /// Readings from before this instant wait; `nil` holds nothing.
    let before: Date?

    init(before: Date?) {
        self.before = before
    }

    init(keychain: KeychainStoring, now: Date = .now) {
        let key = HealthKitAnchorDeviceBinding.keychainKey
        switch keychain.readData(forKey: key) {
        case .missing:
            // Launch makes the marker; without one there was no launch.
            before = nil
        case .unavailable:
            before = .distantFuture
        case .found:
            guard let since = keychain.creationDate(forKey: key) else {
                before = .distantFuture
                return
            }
            // A clock set back does not hold for ever.
            before = (0 ..< Self.settleTime).contains(now.timeIntervalSince(since)) ? since : nil
        }
    }

    var isOver: Bool {
        before == nil
    }

    func releases(_ measurement: Measurement) -> Bool {
        guard let before else { return true }
        return measurement.recordedAt >= before
    }
}

/// A writer that knows when the history must wait, implemented by
/// `HealthKitService`.
protocol HealthHistoryMirrorHolding: Sendable {
    func holdsHistoryMirror() async -> Bool
}

#if canImport(HealthKit)
    extension HealthKitService: HealthHistoryMirrorHolding {
        func holdsHistoryMirror() async -> Bool {
            !HealthMirrorDeviceHold(keychain: keychain).isOver
        }
    }
#endif
