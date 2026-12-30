import Foundation

/// **"Daten zurücksetzen" uploads Apple Health again (1.7).**
///
/// The reset deletes every record on the server, the Apple Health readings
/// included. Until 1.7 the device kept its cursors and its day-total cache,
/// both of which say "already delivered", so after the reset the record held
/// only what arrived from then on. Alex's decision: the record is complete
/// again afterwards.
///
/// The reset arms a one-time marker for the account (a fresh id per reset).
/// The next collection pass drops the committed cursor of every partition the
/// sample collector owns, once per marker (``DurableHealthCursorStore/resetCursorOnce(_:for:requiring:)``),
/// so each partition starts like a fresh one: live from two days back, the
/// history walk backwards in the per-pass budget it always had. There is no
/// burst; the pace is that of a first sync. The marker goes once every
/// partition reset verifies, otherwise the next pass finishes the rest.
///
/// The day totals are forgotten at once by the reset itself
/// (`HealthKitDailyStatsSyncing.forgetUploadedTotals`).
///
/// Every other importer keeps its own note of what it delivered, and each
/// forgets it at the start of its next pass (``owed(by:part:ownerID:defaults:)``):
/// a pass still under way when the reset lands can then write its old note once
/// more without harm, and an importer that is not running right now does it when
/// it next does. What each one does is named in
/// ``HealthSyncCapability/afterDataReset``, so a new importer cannot be left out.
/// Switches and permissions stay as they are.
enum HealthDataResetResync {
    static let keyPrefix = "hl.healthkit.dataResetResync."

    static func key(ownerID: String) -> String {
        keyPrefix + HealthKitBackfillWindowStore.partitionToken(for: ownerID)
    }

    /// Arms a re-upload for `ownerID`. A second reset before the first was
    /// applied arms a new id, so every partition resets once more.
    static func arm(ownerID: String, defaults: UserDefaults) {
        let resetID = "data-reset-" + UUID().uuidString.lowercased()
        defaults.set(resetID, forKey: key(ownerID: ownerID))
        defaults.set(resetID, forKey: latestKey(ownerID: ownerID))
    }

    // MARK: - What each importer still has to forget

    static let latestKeyPrefix = "hl.healthkit.dataReset.latest."
    static let appliedKeyPrefix = "hl.healthkit.dataReset.applied."

    private static func latestKey(ownerID: String) -> String {
        latestKeyPrefix + HealthKitBackfillWindowStore.partitionToken(for: ownerID)
    }

    /// A reset one importer has not followed yet.
    struct Owed {
        let id: String
        fileprivate let appliedKey: String
        fileprivate let defaults: UserDefaults

        /// Once what was delivered is forgotten.
        func settle() {
            defaults.set(id, forKey: appliedKey)
        }
    }

    /// Asked at the start of a pass: is there a data reset this importer (or
    /// this `part` of it, one sample type) has not followed? `nil` for everyone
    /// who never reset.
    static func owed(
        by capability: HealthSyncCapability,
        part: String = "",
        ownerID: String?,
        defaults: UserDefaults
    ) -> Owed? {
        guard let ownerID, let id = defaults.string(forKey: latestKey(ownerID: ownerID)) else { return nil }
        let partition = [capability.rawValue, part, HealthKitBackfillWindowStore.partitionToken(for: ownerID)]
        let appliedKey = appliedKeyPrefix + partition.filter { !$0.isEmpty }.joined(separator: ".")
        guard defaults.string(forKey: appliedKey) != id else { return nil }
        return Owed(id: id, appliedKey: appliedKey, defaults: defaults)
    }

    static func pendingResetID(ownerID: String, defaults: UserDefaults) -> String? {
        defaults.string(forKey: key(ownerID: ownerID))
    }

    /// Forgets `resetID` once it is applied, never a newer one.
    static func finish(_ resetID: String, ownerID: String, defaults: UserDefaults) {
        guard pendingResetID(ownerID: ownerID, defaults: defaults) == resetID else { return }
        defaults.removeObject(forKey: key(ownerID: ownerID))
    }
}

extension HealthSyncCapability {
    /// How an importer forgets what it delivered once the server's record is
    /// gone. No default on purpose: a new importer has to answer.
    enum AfterDataReset {
        /// The sample cursors, one reset per type (``HealthDataResetResync/apply(store:typeIdentifiers:requiring:defaults:)``).
        case sampleCursors
        /// Forgotten by the reset itself.
        case atOnce
        /// At the start of its next pass (``HealthDataResetResync/owed(by:part:ownerID:defaults:)``).
        case nextPass
        /// Keeps no note of what the server holds.
        case nothing
    }

    var afterDataReset: AfterDataReset {
        switch self {
        case .speziSampleCollection: .sampleCursors
        case .dailyStatistics: .atOnce
        case .workoutImport, .ecgUpload, .heartRateBuckets, .nutrientDailyTotals, .moodStateOfMindImport,
             .appleMedicationImport, .cycleImport, .heartHealthEvents, .clinicalLabRecords, .nutritionMeals:
            .nextPass
        // The outbox is emptied by the reset. The mirror writes into Apple
        // Health, where nothing was deleted.
        case .outboxDrain, .serverMirror: .nothing
        }
    }
}

#if canImport(HealthKit)
    extension HealthDataResetResync {
        /// Resets every partition of `typeIdentifiers` for the admitted
        /// account while a reset is armed. Returns how many partitions this
        /// call reset.
        @discardableResult
        static func apply(
            store: DurableHealthCursorStore,
            typeIdentifiers: [String],
            requiring lease: HealthSyncAuthenticatedLease,
            defaults: UserDefaults = .standard
        ) async -> Int {
            guard let resetID = pendingResetID(ownerID: lease.ownerID, defaults: defaults) else { return 0 }
            var reset = 0
            var complete = true
            for typeIdentifier in typeIdentifiers {
                guard let key = lease.cursorKey(typeIdentifier: typeIdentifier) else { continue }
                do {
                    // #300: what a direct connection had brought is gone too.
                    try await store.resetDirectSourcesOnce(resetID, for: key, requiring: lease)
                    if try await store.resetCursorOnce(resetID, for: key, requiring: lease) { reset += 1 }
                } catch {
                    complete = false
                }
            }
            if complete {
                finish(resetID, ownerID: lease.ownerID, defaults: defaults)
            }
            // A count only: no type, no owner.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.info("data reset: \(reset, privacy: .public) partition(s) upload their history again")
            return reset
        }
    }
#endif
