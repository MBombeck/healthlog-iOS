import SwiftUI

/// The integrations list from `GET /api/integrations/overview` (server
/// 1.50.0): the set-up data sources, the set-up delivery channels, and what
/// can still be added, each in the server's order.
///
/// A row shows the name, one line under it (the reason while the status is
/// not active, else when it last worked) and the server's status word. It
/// leads to the page the app already has for it; a source or channel the app
/// cannot manage is shown without a way in.
///
/// Apple Health is the one row whose connection is made on the device. The
/// row is the account's and stays as sent; a device that cannot connect
/// Apple Health adds a note of its own and offers no way in.
struct IntegrationOverviewList: View {
    let overview: IntegrationOverview
    /// Whether this device can connect Apple Health
    /// (``IntegrationOverviewPresentation/deviceConnectsAppleHealth(policy:healthDataAvailable:)``).
    var deviceConnectsAppleHealth = true

    var body: some View {
        let sources = overview.setUp(.source)
        let channels = overview.setUp(.channel)
        let addable = overview.addable
        if !sources.isEmpty {
            HLCard("integration.overview.sources", footer: deviceNote(sources)) {
                ForEach(sources) { setUpRow($0) }
            }
            .accessibilityIdentifier("settings.integrations.overview.sources")
        }
        if !channels.isEmpty {
            HLCard("integration.overview.channels") {
                ForEach(channels) { setUpRow($0) }
            }
            .accessibilityIdentifier("settings.integrations.overview.channels")
        }
        if !addable.isEmpty {
            HLCard("integration.overview.add") {
                ForEach(addable) { addRow($0) }
            }
            .accessibilityIdentifier("settings.integrations.overview.add")
        }
    }

    @ViewBuilder
    private func setUpRow(_ item: IntegrationOverviewItem) -> some View {
        let title = LocalizedStringKey(IntegrationOverviewPresentation.name(item.key))
        let subtitle = LocalizedStringKey(IntegrationOverviewPresentation.metaLine(item))
        Group {
            if let route = IntegrationOverviewPresentation.route(item, deviceConnectsAppleHealth: deviceConnectsAppleHealth) {
                HLSettingsActionRow(
                    icon: IntegrationOverviewPresentation.icon(item.key),
                    title: title,
                    subtitle: subtitle,
                    presents: .push,
                    value: route,
                    trailing: { statusText(item) }
                )
            } else {
                HLSettingsRow(
                    icon: IntegrationOverviewPresentation.icon(item.key),
                    title: title,
                    subtitle: subtitle
                ) {
                    statusText(item)
                }
            }
        }
        .accessibilityIdentifier("settings.integrations.overview.row.\(item.key)")
    }

    @ViewBuilder
    private func addRow(_ item: IntegrationOverviewItem) -> some View {
        let title = LocalizedStringKey(IntegrationOverviewPresentation.name(item.key))
        let line = IntegrationOverviewPresentation.addLine(item, deviceConnectsAppleHealth: deviceConnectsAppleHealth)
        let subtitle = line.isEmpty ? nil : LocalizedStringKey(line)
        Group {
            if let route = IntegrationOverviewPresentation.addRoute(item, deviceConnectsAppleHealth: deviceConnectsAppleHealth) {
                HLSettingsActionRow(
                    icon: IntegrationOverviewPresentation.icon(item.key),
                    title: title,
                    subtitle: subtitle,
                    presents: .push,
                    value: route
                )
            } else {
                HLSettingsRow(
                    icon: IntegrationOverviewPresentation.icon(item.key),
                    title: title,
                    subtitle: subtitle
                )
            }
        }
        .accessibilityIdentifier("settings.integrations.overview.add.\(item.key)")
    }

    /// The device's own note under the account's sources: this device
    /// cannot connect Apple Health.
    private func deviceNote(_ sources: [IntegrationOverviewItem]) -> LocalizedStringKey? {
        IntegrationOverviewPresentation.showsDeviceNote(sources, deviceConnectsAppleHealth: deviceConnectsAppleHealth)
            ? "integration.overview.appleHealth.deviceCannotConnect" : nil
    }

    /// In a row the state is text (Z5a), as on the list this one replaces.
    @ViewBuilder
    private func statusText(_ item: IntegrationOverviewItem) -> some View {
        if let pill = IntegrationOverviewPresentation.pill(item) {
            HLStatusPill(pill, form: .text)
        }
    }
}
