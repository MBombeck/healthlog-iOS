import SwiftUI

/// **The Live Activity question.** One title, one sentence on what the relay
/// sees, two buttons of one size: the same calm sheet as the relay question,
/// raised by the shell once the server offers Live Activity starts, the relay
/// is bound, a medication has its Live Activity on and iOS allows them.
/// "Not now" holds; the switch in Settings stays as the way back.
struct PushRelayLiveActivityQuestionSheet: View {
    @Environment(\.openURL) private var openURL
    let relay: PushRelayStore
    /// The medications with a Live Activity right now, remembered with a no.
    let medicationIds: Set<String>
    let onAnswered: () -> Void
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        HLSheetScaffold(
            "pushRelay.liveActivity.question.title",
            size: .content(measuredHeight: contentHeight),
            isBusy: relay.isWorking,
            closeIdentifier: "pushRelay.liveActivity.question.close",
            onClose: answerNotNow
        ) {
            HLPage {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    Text("pushRelay.liveActivity.question.body")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                    if let privacy = relay.privacyURL {
                        HLLinkButton("Privacy notice", alignment: .leading) { openURL(privacy) }
                            .accessibilityIdentifier("pushRelay.liveActivity.question.privacy")
                    }
                    HLButtonPair {
                        HLButton("pushRelay.liveActivity.question.allow", variant: .primary, isLoading: relay.isWorking) {
                            Task {
                                await relay.allowLiveActivityFromQuestion()
                                onAnswered()
                            }
                        }
                        .accessibilityIdentifier("pushRelay.liveActivity.question.allow")
                    } secondary: {
                        HLButton("Not now", variant: .secondary, action: answerNotNow)
                            .accessibilityIdentifier("pushRelay.liveActivity.question.notNow")
                            .disabled(relay.isWorking)
                    }
                    .padding(.top, HLSpace.xs)
                }
            }
            .hlSheetContentHeight($contentHeight)
        }
        // A required answer: no swipe skips it.
        .interactiveDismissDisabled(true)
    }

    /// The close button answers like "Not now".
    private func answerNotNow() {
        relay.answerLiveActivityNotNow(medicationIds: medicationIds)
        onAnswered()
    }
}
