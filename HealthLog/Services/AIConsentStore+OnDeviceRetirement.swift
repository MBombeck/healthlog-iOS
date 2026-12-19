import Foundation

/// **WO-171 follow-up — retiring the "On-device" assistant choice.**
///
/// An installation that chose "On-device" before this build carries
/// `hl.ai.onDeviceEnabled == true`. ``retireOnDeviceModeIfNeeded()`` runs once
/// per store init: it clears that flag (and the Mini-Coach switch, which only
/// ever ran on-device), so ``AIConsentStore/aiMode`` resolves to `.none`, the
/// honest "No assistant" state, and records that the person should see a short
/// note explaining why. No consent record is touched: on-device never had one.
public extension AIConsentStore {
    /// Set when a stored on-device choice was retired; read by the Assistant
    /// settings and the Coach to show the explanation.
    nonisolated static let onDeviceRetiredNoticeKey = "hl.ai.onDeviceRetiredNotice"

    /// `MiniCoachDefaultsKeys.enabled`, spelled out because the widget target
    /// compiles this store without the Mini-Coach (`OnDeviceRetirementTests`
    /// pins the two equal).
    nonisolated static let miniCoachEnabledKey = "hl.minicoach.enabled"

    /// Clear a stored on-device choice once, when the switch is off. Idempotent.
    func retireOnDeviceModeIfNeeded() {
        guard !OnDeviceHealthText.isEnabled else { return }
        guard defaults.bool(forKey: Self.onDeviceDefaultsKey) else { return }
        defaults.set(false, forKey: Self.onDeviceDefaultsKey)
        defaults.set(false, forKey: Self.miniCoachEnabledKey)
        defaults.set(true, forKey: Self.onDeviceRetiredNoticeKey)
        bumpRevisionForRetirement()
    }

    /// `true` while the person's earlier on-device choice was retired and no
    /// other assistant has been chosen since.
    var showsOnDeviceRetiredNotice: Bool {
        aiMode == .none && defaults.bool(forKey: Self.onDeviceRetiredNoticeKey)
    }
}
