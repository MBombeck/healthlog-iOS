import SwiftUI

/// **#317 — any monitor whose own app writes to Apple Health.**
///
/// HealthLog reads blood pressure from Apple Health, so a cuff from Omron,
/// Withings, Beurer, Boso or anyone else already works once its vendor app
/// writes there. The devices screen only spoke about Bluetooth pairing, which
/// read as "other cuffs are not supported". This page says the reliable path
/// in three steps and hands over the one switch it depends on: the Apple
/// Health access page. Brand names are text only.
struct SettingsVendorMonitorScreen: View {
    var body: some View {
        HLPage {
            HLCard("devices.vendorApp.steps.title") {
                VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                    ForEach(Array(VendorMonitorPath.steps.enumerated()), id: \.offset) { index, step in
                        stepRow(number: index + 1, text: step)
                    }
                }
            }
            HLCard(footer: "devices.vendorApp.brands") {
                HLSettingsActionRow(
                    icon: "heart.fill",
                    title: "devices.vendorApp.healthLink",
                    presents: .push,
                    // A value, so the page survives the privacy shield.
                    value: SettingsRoute.appleHealthDetail
                )
                .accessibilityIdentifier("settings.devices.vendorApp.healthLink")
            }
        }
        .navigationTitle("devices.vendorApp.title")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// A step is a sentence, not a list entry: it wraps in full, with its
    /// number in the row's symbol column.
    private func stepRow(number: Int, text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: HLRowMetrics.gap) {
            HLRowGlyph(symbol: "\(number).circle", tint: HLAccent.userBrandTint)
            HLRowTitle(Text(text))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// #317 — where the vendor-app path is offered. Pure, for the tests.
enum VendorMonitorPath {
    /// The three steps, in order. Computed, because `LocalizedStringKey` is
    /// not `Sendable` and a stored static would be shared mutable state.
    static var steps: [LocalizedStringKey] {
        [
            "devices.vendorApp.step.measure",
            "devices.vendorApp.step.write",
            "devices.vendorApp.step.pickUp"
        ]
    }

    /// The path runs through Apple Health, so it is offered only where the
    /// app reads Apple Health (not on the iPad, `HealthKitAvailabilityPolicy`).
    static func isOffered(readsAppleHealth: Bool) -> Bool {
        readsAppleHealth
    }

    /// The one-line hint in a measurement list's empty state: blood pressure
    /// only, and only where the path is offered.
    static func showsEmptyStateHint(kind: MetricKind, readsAppleHealth: Bool) -> Bool {
        kind == .bloodPressure && isOffered(readsAppleHealth: readsAppleHealth)
    }
}

#Preview("SettingsVendorMonitorScreen") {
    NavigationStack {
        SettingsVendorMonitorScreen()
    }
}
