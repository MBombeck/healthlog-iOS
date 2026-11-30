import Foundation
#if canImport(UserNotifications)
    import UserNotifications
#endif

#if canImport(UserNotifications) && canImport(UIKit)

    /// **#193 (server 1.50.0, HealthLog#1587): "your emergency card is
    /// ready for Wallet".** Title and body come worded from the server; over
    /// the relay the envelope names `EMERGENCY_CARD_WALLET_READY`, over the
    /// server's own key `aps.category` does. The category asks for the
    /// swipe-away, which the server records per person.
    ///
    /// A tap reads the card again and goes straight to PassKit's add sheet
    /// when the pass is live, to Wallet when it is already there, and
    /// otherwise to the emergency card as it stands, with no error and no
    /// swipe-away reported. Without `profile.emergency-card-wallet-ready-push`
    /// none of this runs.
    extension NotificationService {
        nonisolated static let categoryEmergencyWalletReady = RelayTemplate.emergencyWalletReady

        /// No actions; `.customDismissAction` so the swipe-away arrives.
        nonisolated static var emergencyWalletReadyCategory: UNNotificationCategory {
            UNNotificationCategory(
                identifier: categoryEmergencyWalletReady,
                actions: [],
                intentIdentifiers: [],
                options: [.customDismissAction]
            )
        }

        /// `true` when the action belonged to the Wallet push and was handled.
        /// Known by `eventType` (the relay's template, the direct payload) or
        /// by the delivered category (`aps.category`).
        @MainActor
        func handleEmergencyWalletReady(actionID: String, payload: APNsPayload?, category: String? = nil) async -> Bool {
            let isWalletReady = payload?.eventType == Self.categoryEmergencyWalletReady
                || category == Self.categoryEmergencyWalletReady
            guard isWalletReady, emergencyWalletReadyFeature() else { return false }
            if actionID == UNNotificationDismissActionIdentifier {
                await emergencyWalletReadyDismiss?()
                return true
            }
            guard let tap = emergencyWalletReadyTap else {
                deepLinks.handle(.aboutMe)
                return true
            }
            switch await tap() {
            case .addSheet, .openCard:
                // The card presents the prepared add sheet itself.
                deepLinks.handle(.aboutMe)
            case let .viewInWallet(url):
                if let url = url ?? URL(string: "shoebox://") { await openExternalURL?(url) }
            }
            return true
        }
    }

#endif
