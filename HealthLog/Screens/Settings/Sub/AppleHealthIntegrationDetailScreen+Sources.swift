import SwiftUI

extension AppleHealthIntegrationDetailScreen {
    /// One calm line per app that wrote regularly and then stopped, two at
    /// most, in the row of the limited-history line. It goes away once the app
    /// writes again.
    var quietSourcesRow: some View {
        ForEach(Array(sourceLog.quiet(now: Date(), calendar: .current).prefix(2).enumerated()), id: \.offset) { _, source in
            noticeRow(
                "settings.applehealth.source.quiet \(source.name) \(AppleHealthSourcesCard.when(source.newest))",
                icon: "clock.arrow.circlepath"
            )
            .accessibilityIdentifier("settings.applehealth.source.quiet")
        }
    }

    func loadSourceLog() {
        guard let userID = container?.keychain.getString(forKey: KeychainKey.userID) else { return }
        sourceLog = HealthKitSourceLogStore.load(ownerID: userID)
    }
}

/// Every app seen writing to Apple Health with its last reading, under
/// "Advanced". Rows as on the diagnostics page.
struct AppleHealthSourcesCard: View {
    let sources: [HealthKitSourceLog.Source]

    var body: some View {
        HLCard("settings.applehealth.sources.title") {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                ForEach(Array(sources.enumerated()), id: \.offset) { _, source in
                    HLSettingsStatRow(label: Text(verbatim: source.name), value: Self.when(source.newest))
                        .accessibilityElement(children: .combine)
                }
            }
        }
    }

    static func when(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}
