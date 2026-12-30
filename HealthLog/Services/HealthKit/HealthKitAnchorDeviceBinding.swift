import Foundation

/// **H3 (1.7) — HealthKit anchors belong to the device that wrote them.**
///
/// An `HKQueryAnchor` is a position in one device's Health database. The
/// anchors live in `UserDefaults`, which an iCloud or Finder backup carries to
/// a new iPhone, while the Health database there is rebuilt from iCloud and
/// counts differently. Resuming from a foreign anchor can skip readings for
/// days or weeks, or fail the query for good.
///
/// The binding: a random marker in the Keychain under
/// `AfterFirstUnlockThisDeviceOnly` (never in a backup, never synced), and the
/// same marker beside the anchors in `UserDefaults`. At launch the two are
/// compared:
///
/// * equal: same device, nothing happens;
/// * the Keychain has none, the defaults have one: the defaults came from
///   another device (a restore). Every anchor is dropped, so each importer
///   reads again from its chosen start; the server folds what it already has
///   on `externalId`. Migration records and one-time reset markers stay;
/// * the defaults have none: a fresh install, or the first launch after an
///   update from 1.5 or 1.7. The anchors are adopted and stamped, not reset;
/// * the Keychain cannot answer (before the first unlock): nothing is decided.
enum HealthKitAnchorDeviceBinding {
    enum Outcome: Equatable, Sendable {
        case sameDevice
        case stamped
        case foreignAnchorsDropped(count: Int)
        case unknown
    }

    static let keychainKey = "hl.healthkit.deviceMarker"
    static let defaultsKey = "hl.healthkit.anchorDeviceMarker"
    static let setUpKey = "hl.healthkit.setUpHereAt"

    /// When the app was set up on this phone: its first start after a restore,
    /// or as a new installation. What Apple Health does not show from before
    /// proves nothing, it may still be on its way. `nil` on a phone that had the
    /// app before this was noted.
    static func setUpAt(defaults: UserDefaults) -> Date? {
        defaults.object(forKey: setUpKey) as? Date
    }

    /// Whether this phone has held the app's data for so long that what an
    /// earlier build noted here is its own, and its Apple Health is no longer
    /// filling up: the marker is this phone's and a week old, and no change of
    /// phone has been seen since. Anything unknown is a no.
    static func isSettled(
        defaults: UserDefaults = .standard,
        keychain: KeychainStoring = KeychainStore(),
        now: Date = Date()
    ) -> Bool {
        let settled = { (since: Date?) in since.map { now.timeIntervalSince($0) >= HealthMirrorDeviceHold.settleTime } ?? false }
        guard case let .found(data) = keychain.readData(forKey: keychainKey),
              let marker = defaults.string(forKey: defaultsKey), Data(marker.utf8) == data else { return false }
        return settled(keychain.creationDate(forKey: keychainKey)) && (setUpAt(defaults: defaults).map { settled($0) } ?? true)
    }

    /// The `UserDefaults` namespaces that hold anchors (or a dose ledger built
    /// on one). Keys under ``cursorNamespace`` are tombstoned with an empty
    /// blob, as `DurableHealthCursorStore.resetCursorOnce` does; the rest are
    /// removed.
    static let cursorNamespace = "hl.sync.cursor.v2."
    static let anchorPrefixes = [
        "hl.healthkit.anchor.",
        "hl.workout.hk.anchor.",
        "hl.ecg.hk.anchor.",
        "hl.cycle.hk.anchor.",
        "hl.hkevent.anchor.",
        "hl.mood.stateOfMind.anchor.",
        ClinicalLabRecordCursorStore.keyPrefix,
        // Not anchors, but notes on what Apple Health was asked on the other
        // phone: this one asks for itself.
        HKReadinessStore.lastSyncedKeyPrefix,
        HKReadinessStore.bannerDismissedKeyPrefix,
        HKReadinessStore.workoutReadRearmPendingKeyPrefix,
        HKReadinessStore.rmssdReadRequestedKeyPrefix,
        HKReadinessStore.waistReadRequestedKeyPrefix,
        "hl.healthkit.lateRead.",
        "hl.healthkit.lateRead2.",
        HourlyDeletionMark.keyPrefix,
        // Days, not sample ids: the other phone's judgement of its own days.
        AppleHealthPendingDeletions.keyPrefix(.cycleDayLog),
        // Put back to the start instead of removed: an older server needs to
        // know what lies before this phone (`NutritionMealCursor/restoredAt`).
        NutritionMealCursorStore.keyPrefix
    ]

    /// Cursor-namespace keys that carry no position in the Health database.
    static func keepsInCursorNamespace(_ key: String) -> Bool {
        key.hasSuffix(".migration") || key.contains(".reset.")
    }

    @discardableResult
    static func reconcile(
        defaults: UserDefaults,
        keychain: KeychainStoring,
        now: Date = Date(),
        makeMarker: () -> String = { UUID().uuidString }
    ) -> Outcome {
        let stored = defaults.string(forKey: defaultsKey)
        switch keychain.readData(forKey: keychainKey) {
        case .unavailable:
            return .unknown
        case let .found(data):
            guard let marker = String(bytes: data, encoding: .utf8) else { return .unknown }
            if stored == marker { return .sameDevice }
            return bind(to: marker, foreign: stored != nil, defaults: defaults, now: now)
        case .missing:
            let marker = makeMarker()
            do {
                try keychain.setString(marker, forKey: keychainKey)
            } catch {
                return .unknown
            }
            let isNew = !defaults.dictionaryRepresentation().keys.contains {
                $0.hasPrefix(HKReadinessStore.requestedKeyPrefix) || $0.hasPrefix(HKReadinessStore.lastSyncedKeyPrefix)
            }
            if stored == nil, isNew { defaults.set(now, forKey: setUpKey) }
            return bind(to: marker, foreign: stored != nil, defaults: defaults, now: now)
        }
    }

    private static func bind(to marker: String, foreign: Bool, defaults: UserDefaults, now: Date) -> Outcome {
        var dropped = 0
        if foreign {
            dropped = dropAnchors(in: defaults, now: now)
            defaults.set(now, forKey: setUpKey)
        }
        // Stamped last: a process that dies halfway drops again next launch.
        defaults.set(marker, forKey: defaultsKey)
        if foreign {
            HLLog.healthKit.notice("HealthKit anchors of another device dropped after a restore — reading again")
            return .foreignAnchorsDropped(count: dropped)
        }
        return .stamped
    }

    /// Drops every anchor in `defaults`. Returns how many keys it touched.
    static func dropAnchors(in defaults: UserDefaults, now: Date = Date()) -> Int {
        var count = 0
        for key in defaults.dictionaryRepresentation().keys {
            if key.hasPrefix(cursorNamespace) {
                guard !keepsInCursorNamespace(key), defaults.object(forKey: key) is Data else { continue }
                defaults.set(Data(), forKey: key)
                count += 1
            } else if key.hasPrefix(NutritionMealCursorStore.keyPrefix) {
                NutritionMealCursorStore(defaults: defaults).startOnThisDevice(key: key, now: now)
                count += 1
            } else if key.hasPrefix(HKReadinessStore.requestedKeyPrefix) {
                HealthKitReadPermission.moveToNewDevice(key: key, defaults: defaults)
                count += 1
            } else if key.hasPrefix(HRBucketSyncLedgerStore.defaultsKeyPrefix) {
                HRBucketSyncLedgerStore.forgetOpenWork(key: key, defaults: defaults)
            } else if anchorPrefixes.contains(where: key.hasPrefix) {
                defaults.removeObject(forKey: key)
                count += 1
            }
        }
        // Health Records have a sheet of their own, which only the offer in Labs
        // opens. "No" stays a no.
        if ClinicalLabRecordsConsent.current(defaults: defaults) == .requested {
            ClinicalLabRecordsConsent.clearOnLogout(defaults: defaults)
        }
        return count
    }
}
