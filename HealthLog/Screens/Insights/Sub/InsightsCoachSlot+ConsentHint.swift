import SwiftUI

/// Server 1.50.0 (`account.dismissed-hints`, #203): the consent request
/// on the Insights overview is the hint the app shares with the web's
/// `ai-consent-request` tile. Split out of `InsightsOverviewSlots.swift` for
/// its length budget.
extension InsightsCoachSlot {
    /// Whether the account put the consent request away, here or on the web.
    var consentRequestDismissed: Bool {
        appContainer?.dismissedHintsStore.isDismissed(DismissedHint(.aiConsentRequest)) ?? false
    }

    /// The card's close, or `nil` on a server that keeps no closed hints.
    var dismissConsentRequest: (() -> Void)? {
        guard let hints = appContainer?.dismissedHintsStore, hints.isAvailable else { return nil }
        return { Task { await hints.dismiss(DismissedHint(.aiConsentRequest)) } }
    }
}
