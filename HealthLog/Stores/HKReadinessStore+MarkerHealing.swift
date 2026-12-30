import Foundation
#if canImport(HealthKit)
    import HealthKit
#endif

// MARK: - The requested marker heals itself

/// `hl.healthkit.requestedAt.<user>` is bookkeeping about whether THIS ACCOUNT
/// answered the Apple Health sheet. Since the read lock
/// (``HealthKitReadPermission``) nothing reads without it, so a lost marker
/// stops the whole sync. It is set again from proof that belongs to the
/// account:
///
/// - traces only an answered sheet leaves under this account: a batch that
///   reached the server or a HealthKit anchor,
/// - a marker under `_anonymous`: the sheet was answered while the Keychain
///   held a blank account id (b266 to b268, `AuthService+IdentityRecovery`).
///   It is handed to the account once and then gone.
///
/// **What does not heal, on purpose.** Apple Health's own answer (a granted
/// write type, or the system calling the sheet answered) belongs to the app on
/// this device, not to an account. Healing from it let a second account on the
/// same device start loading this device's health data to its server without
/// ever being asked. Such an account, like any installation without account
/// proof, is asked once itself; the system shows no second sheet for types
/// already answered, so that is one tap.
///
/// The one exception is a phone set up from a backup in which this very account
/// had answered (``HealthKitReadPermission/wasAnsweredElsewhere(userID:defaults:)``):
/// there the system's word is enough, because the account was asked. Where the
/// system still has something to ask, the dashboard card offers the sheet.
///
/// A fresh installation has no proof: it reads nothing until its sheet ran.
extension HKReadinessStore {
    /// For the launch step: it asks before any scene exists and before any
    /// importer was asked to start, so setting the marker is all it takes.
    /// Returns the marker afterwards.
    @discardableResult
    public func migrateRequestedMarkerFromGrants() -> Bool {
        if !hasEverRequestedAuthorization, hasAccountProofOfAnsweredSheet {
            adoptRequestedMarker()
        }
        return hasEverRequestedAuthorization
    }

    /// From ``refresh()``. The marker is set through the service's
    /// `noteReadingAnswered()`, so the importers that were asked for while
    /// reading was closed start now and do not wait for the next launch.
    func healRequestedMarker() async {
        guard !hasEverRequestedAuthorization else { return }
        var isProven = hasAccountProofOfAnsweredSheet
        if !isProven, HealthKitReadPermission.wasAnsweredElsewhere(userID: currentUserID, defaults: defaults) {
            isProven = await authorizationSheetAnswered(leavingOutLate: true) == true
        }
        guard isProven else { return }
        #if canImport(HealthKit)
            await (healthKit as? any HealthKitServiceProtocol)?.noteReadingAnswered()
        #endif
        adoptRequestedMarker()
    }

    private var hasAccountProofOfAnsweredSheet: Bool {
        let userID = currentUserID
        return HealthKitReadPermission.hasAccountEvidence(userID: userID, defaults: defaults)
            || HealthKitReadPermission.hasAnonymousMarker(userID: userID, defaults: defaults)
    }

    private func adoptRequestedMarker() {
        markAuthorizationRequested()
        HealthKitReadPermission.retireAnonymousMarker(userID: currentUserID, defaults: defaults)
        HLLog.healthKit.notice("HealthKit sheet marker restored for this account from existing proof")
    }

    /// The question behind ``authorizationSheetAnswered()``, with or without the
    /// types that joined after the first sheet.
    func authorizationSheetAnswered(leavingOutLate late: Bool) async -> Bool? {
        #if canImport(HealthKit)
            guard let service = healthKit as? any HealthKitServiceProtocol else { return nil }
            let share = service.defaultWriteTypes()
                .filter { !late || !Self.lateShareIdentifiers.contains($0.identifier) }
            let read = service.defaultReadTypes()
                .filter { !late || !Self.lateReadIdentifiers.contains($0.identifier) }
            switch await service.authorizationRequestStatus(toShare: share, read: read) {
            case .unnecessary: return true
            case .shouldRequest: return false
            default: return nil
            }
        #else
            return nil
        #endif
    }
}
