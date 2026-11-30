import SwiftUI

/// The frame every native setup screen shares: symbol, question, one line
/// under it, the answers, and the actions pinned at the bottom edge.
struct SetupStepScaffold<Content: View>: View {
    let symbol: String
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let isWorking: Bool
    var canContinue = true
    let onContinue: () -> Void
    /// `nil` for a question that has to be answered.
    var onSkip: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        HLPage {
            VStack(alignment: .leading, spacing: HLLayout.rowGap) {
                Image(systemName: symbol)
                    .font(.hlIcon(HLIconSize.display))
                    .foregroundStyle(HLText.primary)
                    .accessibilityHidden(true)
                Text(title)
                    .hlText(.pageTitle)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .hlText(.pageSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .scrollDismissesKeyboard(.interactively)
        .hlBottomBar {
            VStack(spacing: HLLayout.rowGap) {
                HLButton("Continue", isLoading: isWorking, action: onContinue)
                    .disabled(!canContinue || isWorking)
                    .accessibilityIdentifier("setup.step.continue")
                if let onSkip {
                    HLLinkButton("setup.step.skip", action: onSkip)
                        .disabled(isWorking)
                        .accessibilityIdentifier("setup.step.skip")
                }
            }
        }
    }
}
