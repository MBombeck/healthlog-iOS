import SwiftUI

/// **Insights "Enable the coach" re-engage card.**
///
/// Rendered on the Insights overview when the Coach is currently SUPPRESSED
/// (`aiMode == .none`) but a server provider IS configured and consent is merely
/// missing or was declined once. A declined auto-sheet permanently silences the
/// shell auto-gate (`AuthenticatedShell.swift:250`), so without this card the
/// Insights coach surface is a silent dead end — no path back to the Coach.
///
/// This is the calm counterpart to `AskCoachHeroCard` (the colourful consented-on
/// hero): a quiet `HLCard` with one clear primary action that re-opens the consent
/// choice. Tapping routes through `AIConsentStore.requestExplicitPrompt()`, which
/// presents the consent sheet REGARDLESS of a prior decline; on accept the grant
/// clears the silenced state and the Coach takes over.
///
/// Monochrome by doctrine — the AI-brand colour moment is reserved for the
/// consented hero; an opt-in prompt stays neutral.
///
/// **Server 1.50.0 (`account.dismissed-hints`).** The web shows the same
/// request as a tile on its Insights overview that can be put away ("Not
/// now"), remembered on the account as `ai-consent-request`. With the key the
/// card offers the same close (`onDismiss`) and stays away once it is closed
/// on any device. Putting it away is no answer to the consent question.
struct CoachReengageCard: View {
    let action: () -> Void
    /// Puts the card away for the account; `nil` on a server that keeps no
    /// closed hints, where the card has no close.
    var onDismiss: (() -> Void)?

    var body: some View {
        // The title is the promise, the button the action; the title used
        // to repeat the button.
        HLCard("coach.reengage.title", trailing: {
            if let onDismiss {
                HLDismissButton(label: "coach.reengage.dismiss", action: onDismiss)
                    .accessibilityIdentifier("InsightsScreen.coachReengageCard.dismiss")
            }
        }, content: {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Text("coach.reengage.body")
                    .font(.hlSubhead)
                    .foregroundStyle(HLText.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HLButton("Enable the coach", variant: .primary, action: action)
                    .accessibilityIdentifier("InsightsScreen.coachReengageCard.button")
            }
        })
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("InsightsScreen.coachReengageCard")
    }
}

#Preview("CoachReengageCard") {
    VStack(spacing: HLLayout.cardGap) {
        CoachReengageCard {}
    }
    .padding(HLLayout.pageMargin)
    .background(HLSurface.primary)
}
