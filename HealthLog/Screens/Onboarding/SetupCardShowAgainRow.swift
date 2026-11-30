import SwiftUI

/// Settings, Account: "Show the setup card again". Lifts the account-wide
/// hide of the "Finish setting up" card (`PATCH /api/setup`), so it shows
/// again on every device while rows are open.
struct SetupCardShowAgainRow: View {
    var isWorking = false
    var failed = false
    let action: () -> Void

    var body: some View {
        HLSettingsActionRow(
            icon: "checklist",
            title: "setup.card.showAgain",
            subtitle: failed ? "setup.card.showAgain.failed" : "setup.card.showAgain.detail",
            presents: .confirm,
            action: action
        )
        .disabled(isWorking)
        .accessibilityIdentifier("settings.account.showSetupCardRow")
    }
}
