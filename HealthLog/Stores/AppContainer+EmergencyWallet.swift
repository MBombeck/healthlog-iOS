import Foundation
#if canImport(UIKit)
    import UIKit
#endif

extension AppContainer {
    /// The account of the record on screen; `nil` for the person's own.
    var activeRecordID: String? {
        guard case let .authenticated(user) = authStore.phase else { return nil }
        return user.accountAccess.active?.accountId
    }

    /// #193 — the Wallet card's store: the live client, PassKit, the
    /// record on screen from the signed-in user's selected grant, and the
    /// instance origin for "Create on the web".
    func makeEmergencyWalletStore() -> EmergencyWalletStore {
        let keychain = keychain
        #if canImport(PassKit) && canImport(UIKit)
            let library: EmergencyWalletLibrary = PassKitWalletLibrary()
        #else
            let library: EmergencyWalletLibrary = UnavailableWalletLibrary()
        #endif
        return EmergencyWalletStore(
            transport: EmergencyWalletRepository(api: api),
            library: library,
            record: { [weak self] in
                guard let authStore = self?.authStore, case let .authenticated(user) = authStore.phase else { return .other }
                return EmergencyWalletRecord.from(active: user.accountAccess.active)
            },
            recordID: { [weak self] in self?.activeRecordID },
            origin: { AppEnvironment.currentBaseURL(keychain: keychain) }
        )
    }

    #if canImport(UserNotifications) && canImport(UIKit)
        /// #193 (HealthLog#1587): the tap on the "ready for Wallet" push
        /// and its swipe-away reach the Wallet store; the pass opens in
        /// Wallet through the system. The store is built on the first tap.
        func wireEmergencyWalletReadyPush() {
            notifications.emergencyWalletReadyTap = { [weak self] in
                await self?.emergencyWalletStore.readyPushTapped() ?? .openCard
            }
            notifications.emergencyWalletReadyDismiss = { [weak self] in
                await self?.emergencyWalletStore.readyPushDismissed()
            }
            notifications.openExternalURL = { url in
                await UIApplication.shared.open(url)
            }
        }
    #endif

    /// Foreground and after a sync: keep an installed pass current. No-op
    /// without the features key (the store asks for nothing then).
    func refreshEmergencyWallet() async {
        await emergencyWalletStore.refresh()
    }

    /// Foreground: the hints closed on another device, and a close made here
    /// that has not reached the server yet (#203). No-op without the
    /// features key.
    func refreshDismissedHints() async {
        await dismissedHintsStore.refresh()
    }
}

/// A platform without Wallet: nothing is ever installed or added.
@MainActor
final class UnavailableWalletLibrary: EmergencyWalletLibrary {
    var canAddPasses: Bool {
        false
    }

    func installedPass(typeIdentifier _: String, serialNumber _: String) -> InstalledWalletPass? {
        nil
    }

    func prepare(_: Data, summary _: EmergencyWalletPass) throws -> PreparedWalletPass {
        throw HLError.decoding("Wallet is not available")
    }

    func replace(with _: Data) throws -> Bool {
        false
    }

    func remove(typeIdentifier _: String, serialNumber _: String) {}
}
