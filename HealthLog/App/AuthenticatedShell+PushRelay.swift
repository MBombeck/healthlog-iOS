import SwiftUI

// MARK: - Push relay question

/// The one relay question (#190 5.1 (3)) right after sign-in, owned by the
/// shell like the AI consent sheet. The shell is mounted only after sign-in,
/// the disclaimer and the onboarding's notification permission, so the sheet
/// continues that flow. An account that was signed in already meets the same
/// question as the dashboard card (`PushRelayDashboardSection`).
///
/// It never preempts a sheet that is up or still animating (the AI consent
/// sheet or any shell sheet): those dismissals, a tab change and the store's
/// own change re-evaluate it. Nor does it preempt a presentation the shell
/// does not drive (`ShellQuestionStage`, the 355 crash): it waits for it.
extension AuthenticatedShell {
    func evaluateRelayQuestion() {
        #if canImport(UserNotifications) && canImport(UIKit)
            guard !showsRelayQuestion, let relay = container?.pushRelay else { return }
            let relayDue = !relayQuestionDeferred && RelayQuestionGate.asks(
                relayAsks: relay.asksRelayQuestion && relay.asksInSignInFlow,
                aiConsentUp: pendingConsentProvider != nil,
                shellSheetsIdle: sheetGate.isIdle
            )
            // The Live Activity question follows the same order. Its answer
            // is stored, so it needs no per-launch flag.
            let liveActivityDue = !relayDue && RelayQuestionGate.asks(
                relayAsks: liveActivityQuestionDue,
                aiConsentUp: pendingConsentProvider != nil,
                shellSheetsIdle: sheetGate.isIdle
            )
            switch ShellQuestionStage.decide(due: relayDue || liveActivityDue, stage: ShellPresentationStage.current()) {
            case .ask:
                relayQuestionIsLiveActivity = liveActivityDue
                showsRelayQuestion = true
            case .wait:
                waitForClearStage()
            case .none:
                break
            }
        #endif
    }

    /// The medications whose Live Activity is on (the server's opt-in, which
    /// its relay start reads), paused and ended ones left out.
    var liveActivityMedicationIds: Set<String> {
        Set((container?.medicationsStore.medications ?? [])
            .filter { $0.liveActivityEnabled == true && $0.pausedAt == nil && $0.endedAt == nil }
            .map(\.id))
    }

    /// Both questions' state in one value: a change of either re-evaluates.
    var relayQuestionsDue: [Bool] {
        [container?.pushRelay.asksRelayQuestion ?? false, liveActivityQuestionDue]
    }

    /// The Live Activity question is due (`RelayLiveActivityQuestionGate`).
    /// Read in `body`, so the relay's state and the medication list are
    /// observed.
    var liveActivityQuestionDue: Bool {
        #if canImport(UserNotifications) && canImport(UIKit) && canImport(ActivityKit)
            container?.pushRelay.asksLiveActivityQuestion(
                medicationIds: liveActivityMedicationIds,
                activitiesAllowed: container?.medicationLiveActivityController.areActivitiesEnabled ?? false
            ) ?? false
        #else
            false
        #endif
    }

    /// The question left the stage. A "Turn on" that could not complete (no
    /// key could be made) leaves the question open: the dashboard card then
    /// carries it, never a second sheet. Then any parked shell sheet takes
    /// the stage.
    func relayQuestionDismissed() {
        if relayQuestionIsLiveActivity {
            relayQuestionIsLiveActivity = false
        } else {
            relayQuestionDeferred = true
            #if canImport(UserNotifications) && canImport(UIKit)
                container?.pushRelay.asksInSignInFlow = false
            #endif
        }
        resumeParkedSheet()
    }

    @ViewBuilder
    var relayQuestionSheet: some View {
        #if canImport(UserNotifications) && canImport(UIKit)
            if let relay = container?.pushRelay {
                if relayQuestionIsLiveActivity {
                    PushRelayLiveActivityQuestionSheet(relay: relay, medicationIds: liveActivityMedicationIds) {
                        showsRelayQuestion = false
                    }
                } else {
                    PushRelayQuestionSheet(relay: relay) { showsRelayQuestion = false }
                }
            }
        #endif
    }
}

/// When the shell raises the relay question. Pure, so the order against the
/// other shell presentations is testable without a host.
enum RelayQuestionGate {
    static func asks(relayAsks: Bool, aiConsentUp: Bool, shellSheetsIdle: Bool) -> Bool {
        relayAsks && !aiConsentUp && shellSheetsIdle
    }
}
