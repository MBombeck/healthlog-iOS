import Foundation
@testable import HealthLog
import Testing

/// The settings travel in a backup, Apple Health does not travel with them. A
/// position in Apple Health, or a note about what "this phone" did, is wrong on
/// the next one. Every key of that kind is either dropped by
/// ``HealthKitAnchorDeviceBinding`` or stands below with the reason it may stay.
///
/// A new key fails here until somebody has decided which of the two it is.
@Suite("Settings that belong to one phone")
struct DeviceBoundDefaultsTests {
    /// May travel, and why.
    private static let travels: [String: String] = [
        // What the server has. The same on every phone, and doing it again on a
        // half-filled Apple Health could only make it worse.
        "hl.ecg.hk.confirmed.": "sample ids the server confirmed",
        "hl.healthkit.dailyStatsAllTimeBackfillCompleted.": "the server has the history; again would send half days",
        "hl.healthkit.dailyStatsTypeBackfillCompleted.": "the server has the history; again would send half days",
        "hl.healthkit.nutrientBackfillCompleted.": "the server has the history; again would send half days",
        "hl.healthkit.hourlyStats.v1.": "days and hours the server took",
        "hl.healthkit.hrBucketLedger.": "which form each day has on the server; its open days are dropped",
        "hl.ingest.pendingDeletes.": "sample ids Apple Health reported deleted",
        "hl.workout.hk.backlog.": "sample ids the server took ahead of the anchor",
        "hl.workout.hrBackfill.": "an instant in the history, not a position in the database",
        "hl.medications.appleHealth.conceptMap.": "server ids by a derived concept key",
        "hl.medications.appleHealth.conceptKeySchema.": "the version of that map",
        "hl.healthkit.serverMirror.tombstones.v2.": "server ids of copies the person deleted",
        "hl.healthkit.serverMirror.changes.v1.": "a position in the server's list of changes",
        "hl.healthkit.historicalBackfill.v.": "copies in Apple Health, which iCloud brings along",
        "hl.healthkit.nutrientRefusals.": "rows the server refused, for the list of refusals",
        // Instants: the next read starts there or earlier, on any phone.
        "hl.healthkit.dailyStatsDirtyFrom.": "a day to read again from",
        "hl.healthkit.dailyStatsLastSweepEndUTC.": "an instant",
        "hl.healthkit.nutrientLastSweepEndUTC.": "an instant",
        "hl.healthkit.hrBucketLastBucketUTC.": "an instant",
        "hl.healthkit.hrBucketCutoverDayUTC.": "the day the account changed its form",
        "hl.healthkit.hrUploadModeSchedule.": "the day the account changed its form",
        "hl.medications.appleHealth.doseCursor.": "an instant",
        // A reset of the server's data, and who still has to read again.
        "hl.healthkit.dataReset.applied.": "names a reset, not a position",
        "hl.healthkit.dataReset.latest.": "names a reset, not a position",
        "hl.healthkit.dataResetResync.": "names a reset, not a position",
        // Counters and offsets that only shift where a pass begins or gives up.
        "hl.healthkit.nutrientHeldSweeps.": "a counter",
        "hl.healthkit.somUnreadable.": "a counter",
        "hl.hkevent.heldRejections.": "a counter",
        "hl.healthkit.collectionRotationOffset": "where a pass begins",
        "hl.healthkit.historyRotationOffset": "where a pass begins",
        // The person's choices.
        "hl.ecg.uploadFromAppleHealth": "a choice",
        "hl.healthkit.backfillWindow.": "a choice",
        "hl.labs.healthRecords.consent.v1": "a no is a choice; a yes is taken back, the sheet is asked per phone",
        "hl.workoutRoutes.optIn.": "a choice",
        // Asked for on the old phone: this one asks for itself.
        "hl.healthkit.requestedAt.": "becomes requestedElsewhere",
        "hl.healthkit.requestedElsewhere.": "counts only once this phone's Apple Health says so too",
        "hl.healthkit.workoutReadMigrated.": "this phone's own sheet asks for workouts",
        "hl.healthkit.setUpHereAt": "set anew with every change of phone",
        // Shown, never decided on.
        "hl.healthkit.sourceLog.": "shown only",
        "hl.healthkit.statsUploadLog.": "shown only",
        "hl.nutrients.macroUnreadable": "shown only, set by every sweep",
        "hl.hksync.lastAppRefreshWakeAt": "shown only",
        "hl.hksync.lastBackgroundObservationAt": "shown only",
        "hl.hksync.lastCollectionTriggerAt": "shown only",
        "hl.hksync.lastCollectionTriggerSource": "shown only",
        "hl.hksync.lastProcessingWakeAt": "shown only",
        "hl.hksync.lastPushWakeAt": "shown only",
        "hl.hksync.lastServerAcceptance.v1": "shown only",
        "hl.hksync.pass.v1": "shown only",
        "hl.hksync.persistedLastObservation": "shown only",
        "hl.hksync.workout.delivery.v1": "shown only",
        "hl.hksync.workout.history.v1": "shown only",
        // Facts about the server, read again at the next start.
        "hl.healthkit.acceptedTypes": "the server's list",
        "hl.healthkit.serverVersion": "the server's version",
        // The binding itself.
        "hl.healthkit.anchorDeviceMarker": "compared with the keychain at launch",
        "hl.healthkit.deviceMarker": "the keychain's own, never in the settings",
        // Nothing about Apple Health or this phone's uploads.
        "dev.healthlog.app.notif.sentRegistration.v1": "a hash over the push token, which differs on a new phone",
        "hl.cycle.hk.importActive": "written at every start",
        "hl.emergencyWallet.ledger.v1": "what stands on the Wallet card",
        "hl.install.sentinel": "tells an installation from a first one",
        "hl.nutrients.macroDays.": "removed at the next sweep",
        "hl.pushRelay.receiptsReported": "an envelope id; a new phone gets new ones",
        "hl.settings.accountLanguage.backfillSettled.v1": "a setting moved to the server",
        "hl.sync.firstLoginBannerCompleted": "a hint already shown",
        "hl.syncMode": "removed at launch"
    ]

    private static func isDropped(_ key: String) -> Bool {
        key.hasPrefix(HealthKitAnchorDeviceBinding.cursorNamespace)
            || HealthKitAnchorDeviceBinding.anchorPrefixes.contains(where: key.hasPrefix)
    }

    /// Everything about Apple Health, and elsewhere what sounds like a position
    /// or a note of something sent.
    private static func isConcerned(_ key: String) -> Bool {
        let area = /^hl\.(healthkit|ingest|hksync|hkevent|sync|workout|ecg|cycle\.hk|mood\.stateOfMind|nutri|labs\.healthRecords|medications\.appleHealth)/
        let word = /anchor|cursor|delet|tombstone|sweep|backfill|ledger|backlog|confirmed|posted|sent|delivered|reported|dirty|bucket|watermark|upload|import/
            .ignoresCase()
        return key.contains(area) || key.contains(word)
    }

    private static func keysInSources() throws -> [String: String] {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HealthLog")
        let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
        var keys: [String: String] = [:]
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("\"hl.") || source.contains("\"dev.healthlog.") else { continue }
            for line in source.split(separator: "\n") where line.contains("\"hl.") || line.contains("\"dev.healthlog.") {
                guard !line.drop(while: \.isWhitespace).hasPrefix("//") else { continue }
                for match in line.matches(of: /"((?:hl|dev\.healthlog)\.[A-Za-z0-9_.\-]+)/) where isConcerned(String(match.1)) {
                    keys[String(match.1)] = file.lastPathComponent
                }
            }
        }
        return keys
    }

    @Test("every key about Apple Health or about something sent is bound to the phone or has a reason not to be")
    func everyKeyIsDecided() throws {
        let keys = try Self.keysInSources()
        #expect(keys.count > 60, "the sources were read")
        for (key, file) in keys.sorted(by: { $0.key < $1.key }) {
            #expect(
                Self.isDropped(key) != (Self.travels[key] != nil),
                "\(key) in \(file): add it to HealthKitAnchorDeviceBinding or, with a reason, to this list"
            )
        }
        #expect(Set(Self.travels.keys).subtracting(keys.keys).isEmpty, "a reason for a key that is gone")
    }

    @Test("the notes on what was asked go with a change of phone, a no stays a no, an update keeps everything")
    func askedAgain() throws {
        let gone = [
            "hl.healthkit.lastSyncedAt.a", "hl.healthkit.lateRead2.X.a", "hl.healthkit.rmssdReadRequested.a",
            "hl.healthkit.waistReadRequested.a", "hl.healthkit.requestedAt.a"
        ]
        for answer in [ClinicalLabRecordsConsent.requested, .declined] {
            let defaults = try #require(UserDefaults(suiteName: "device-bound-\(UUID().uuidString)"))
            for key in gone {
                defaults.set(true, forKey: key)
            }
            defaults.set(true, forKey: "hl.healthkit.requestedAt._anonymous")
            ClinicalLabRecordsConsent.record(answer, defaults: defaults)
            HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
            #expect(gone.allSatisfy { defaults.object(forKey: $0) != nil })
            #expect(HealthKitAnchorDeviceBinding.setUpAt(defaults: defaults) == nil, "an update knows no date")

            let now = Date(timeIntervalSince1970: 1_798_113_600)
            HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain(), now: now)
            #expect(gone.allSatisfy { defaults.object(forKey: $0) == nil })
            #expect(HealthKitReadPermission.wasAnsweredElsewhere(userID: "a", defaults: defaults))
            #expect(!HealthKitReadPermission.hasAnonymousMarker(userID: "a", defaults: defaults))
            #expect(!HealthKitReadPermission.hasAccountEvidence(userID: "a", defaults: defaults), "nothing sets the marker again by itself")
            #expect(ClinicalLabRecordsConsent.current(defaults: defaults) == (answer == .declined ? .declined : .notAsked))
            #expect(HealthKitAnchorDeviceBinding.setUpAt(defaults: defaults) == now)
        }
        let new = try #require(UserDefaults(suiteName: "device-bound-\(UUID().uuidString)"))
        HealthKitAnchorDeviceBinding.reconcile(defaults: new, keychain: InMemoryKeychain(), now: .distantPast)
        #expect(HealthKitAnchorDeviceBinding.setUpAt(defaults: new) == .distantPast, "a new installation")
    }

    private struct DatedKeychain: KeychainStoring {
        let marker: String?
        let date: Date?
        func setString(_: String, forKey _: String) throws {}
        func getString(forKey _: String) -> String? {
            marker
        }

        func setData(_: Data, forKey _: String) throws {}
        func getData(forKey _: String) -> Data? {
            marker.map { Data($0.utf8) }
        }

        func remove(forKey _: String) throws {}
        func removeAll() throws {}
        func creationDate(forKey _: String) -> Date? {
            date
        }
    }

    @Test("a phone counts as the same only with its own marker, a week old, and no change of phone since")
    func settledPhone() throws {
        let now = Date(timeIntervalSince1970: 1_798_113_600), day = 86400.0
        let defaults = try #require(UserDefaults(suiteName: "device-bound-\(UUID().uuidString)"))
        defaults.set("mine", forKey: HealthKitAnchorDeviceBinding.defaultsKey)
        let isSettled = { (marker: String?, age: Double?) in
            HealthKitAnchorDeviceBinding.isSettled(
                defaults: defaults,
                keychain: DatedKeychain(marker: marker, date: age.map { now.addingTimeInterval(-$0 * day) }),
                now: now
            )
        }
        #expect(isSettled("mine", 7) && isSettled("mine", 400))
        #expect(!isSettled("mine", 6.9), "Apple Health may still be filling up")
        #expect(!isSettled("theirs", 400) && !isSettled(nil, 400) && !isSettled("mine", nil))
        defaults.set(now.addingTimeInterval(-2 * day), forKey: HealthKitAnchorDeviceBinding.setUpKey)
        #expect(!isSettled("mine", 400), "a backup of another phone came onto this one")
        defaults.set(now.addingTimeInterval(-8 * day), forKey: HealthKitAnchorDeviceBinding.setUpKey)
        #expect(isSettled("mine", 400))
    }

    /// A stored Apple Health anchor is a position by definition.
    @Test("a struct that keeps an anchor is stored under a dropped key")
    func cursorsWithAnAnchor() {
        for key in [ClinicalLabRecordCursorStore.keyPrefix, NutritionMealCursorStore.keyPrefix] {
            #expect(Self.isDropped(key))
        }
    }

    @Test("a restored iPhone reads lab results and meals from the start and keeps what is named by id")
    func restore() throws {
        let defaults = try #require(UserDefaults(suiteName: "device-bound-\(UUID().uuidString)"))
        let labs = ClinicalLabRecordCursorStore(defaults: defaults), meals = NutritionMealCursorStore(defaults: defaults)
        var lab = ClinicalLabRecordCursor()
        lab.anchor = Data([1])
        labs.save(lab, owner: "a")
        var meal = NutritionMealCursor()
        meal.correlationAnchor = Data([1])
        meal.looseAnchor = Data([1])
        meal.since = .distantPast
        meal.pendingDeletes = ["x"]
        meals.save(meal, owner: "a")

        HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: InMemoryKeychain())
        #expect(labs.load(owner: "a") == lab && meals.load(owner: "a") == meal, "an update keeps them")

        let now = Date(timeIntervalSince1970: 1_798_113_600)
        let phoneB = InMemoryKeychain()
        HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: phoneB, now: now)
        #expect(labs.load(owner: "a").anchor == nil)
        let restored = meals.load(owner: "a")
        #expect(restored.correlationAnchor == nil && restored.looseAnchor == nil)
        #expect(restored.since == now && restored.restoredAt == now)
        #expect(restored.pendingDeletes == ["x"])
        HealthKitAnchorDeviceBinding.reconcile(defaults: defaults, keychain: phoneB, now: .distantFuture)
        #expect(meals.load(owner: "a") == restored, "once")
    }
}
