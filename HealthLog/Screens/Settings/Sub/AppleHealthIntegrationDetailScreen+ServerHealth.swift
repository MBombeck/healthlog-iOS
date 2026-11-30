import SwiftUI

extension AppleHealthIntegrationDetailScreen {
    /// What the server says about this phone's deliveries
    /// (`health` on `GET /api/integrations/healthkit`), one sentence per
    /// reason. No button: the device-side permission flow is the connect
    /// button of the same card. Nothing on a server before v1.42.4.
    ///
    /// #198 (server 1.50.0): an iPhone of the account that has gone quiet
    /// gets one small footnote line under it.
    /// Nothing on an older server or while every phone delivers.
    @ViewBuilder
    var serverHealthLine: some View {
        if let health = store.hkConfig?.health {
            ConnectionHealthSection(health: health)
        }
        let quiet = store.hkConfig?.quietDevices ?? []
        if !quiet.isEmpty {
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                ForEach(Array(quiet.enumerated()), id: \.offset) { _, device in
                    Text(verbatim: Self.quietDeviceLine(device))
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("integration.health.quietDevices")
        }
    }

    /// "iPhone17,1: quiet since 23 Nov 2026, 08:00. Opening HealthLog on it
    /// once is enough." (the web's `settings.appleHealth.quietSince`). The
    /// model is shown as the device registered it; without one, "An iPhone".
    nonisolated static func quietDeviceLine(_ device: HealthKitQuietDevice) -> String {
        let model = device.model.flatMap { $0.isEmpty ? nil : $0 }
            ?? String(localized: "integration.health.quietDevice.unnamed")
        let when = HLDateFormat.dateTime(device.quietSince)
        return String(localized: "integration.health.quietDevice \(model) \(when)")
    }
}
