import Foundation
#if canImport(UIKit)
    import UIKit
#endif

/// Why iOS does not let the sync run while the app is closed (#299).
///
/// One reason at a time. Low Power Mode comes first: it switches the
/// background refresh off for every app, whatever the switch says, and ends
/// on its own.
enum HealthSyncBackgroundHold: Equatable, Sendable {
    case lowPowerMode
    /// The person switched it off, for this app or for all.
    case refreshOff
    /// A device restriction; nobody can change it in the app's settings.
    case refreshRestricted

    /// iOS's two answers, also read by the diagnostics report.
    struct Conditions: Equatable, Sendable {
        enum Refresh: String, Sendable {
            case available, denied, restricted, unknown
        }

        var refresh: Refresh
        var isLowPowerMode: Bool

        var hold: HealthSyncBackgroundHold? {
            if isLowPowerMode { return .lowPowerMode }
            switch refresh {
            case .denied: return .refreshOff
            case .restricted: return .refreshRestricted
            case .available, .unknown: return nil
            }
        }

        #if canImport(UIKit)
            @MainActor
            static var current: Conditions {
                let refresh: Refresh = switch UIApplication.shared.backgroundRefreshStatus {
                case .available: .available
                case .denied: .denied
                case .restricted: .restricted
                @unknown default: .unknown
                }
                return Conditions(refresh: refresh, isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
            }
        #endif
    }
}
