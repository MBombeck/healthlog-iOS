import SwiftUI
import UIKit

extension AppleHealthIntegrationDetailScreen {
    /// The calm line that says iOS holds back the background sync, in the row
    /// of the limited-history line, only for a connection that can send. The
    /// link sits under it like "review write access" under its notice.
    @ViewBuilder
    var backgroundHoldRow: some View {
        if let backgroundHold,
           Self.isConnected(status: Self.shownStatus(hkReadiness.surfaceStatus, action: connectionAction))
        {
            noticeRow(Self.text(backgroundHold), icon: "moon.zzz")
                .accessibilityIdentifier("settings.applehealth.backgroundHold")
            if backgroundHold == .refreshOff, let url = URL(string: UIApplication.openSettingsURLString) {
                HLLinkButton("settings.hkdiag.limits_openIosSettings", alignment: .leading) {
                    UIApplication.shared.open(url)
                }
                .accessibilityIdentifier("settings.applehealth.backgroundHold.settings")
            }
        }
    }

    static func text(_ hold: HealthSyncBackgroundHold) -> LocalizedStringKey {
        switch hold {
        case .lowPowerMode: "settings.applehealth.hold.lowPower"
        case .refreshOff: "settings.applehealth.hold.refreshOff"
        case .refreshRestricted: "settings.applehealth.hold.refreshRestricted"
        }
    }
}

extension View {
    /// Keeps `hold` at what iOS says while this view is on screen, so the line
    /// goes away by itself once the switch is on or Low Power Mode ends.
    func tracksBackgroundHold(_ hold: Binding<HealthSyncBackgroundHold?>) -> some View {
        modifier(BackgroundHoldTracking(hold: hold))
    }
}

private struct BackgroundHoldTracking: ViewModifier {
    @Binding var hold: HealthSyncBackgroundHold?

    func body(content: Content) -> some View {
        content
            .task { await follow(UIApplication.backgroundRefreshStatusDidChangeNotification) }
            .task { await follow(.NSProcessInfoPowerStateDidChange) }
    }

    private func follow(_ name: Notification.Name) async {
        hold = HealthSyncBackgroundHold.Conditions.current.hold
        for await _ in NotificationCenter.default.notifications(named: name) {
            hold = HealthSyncBackgroundHold.Conditions.current.hold
        }
    }
}
