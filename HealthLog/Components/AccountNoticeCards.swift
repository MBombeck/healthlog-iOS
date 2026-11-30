import SwiftUI

// The two account notices of the dashboard's day column (BUGHUNT-2-AUTH,
// Befund 6 and 7). Each self-hides; both share one card layout with the
// Apple Health notices beside them: icon, title, text, one text button and,
// where the notice can be hidden, the ✕ as its own accessibility element.

/// **Befund 6 (server 1.50): the second-factor grace period.** While a policy
/// gives the account time to add a second factor (`mfaEnrollment.state ==
/// "grace"`), the app says so once, with the date, as the web does
/// (`auth.enrollMfa.graceBanner`). Hidden per deadline.
///
/// Past the date (`required`) server 1.50 still serves the session and only
/// refuses a new sign-in (26.11.), so the same card
/// says that, not hideable, instead of a gate. The gate rises only when the
/// server actually refuses this session with a `403` (server 1.51).
struct MfaEnrollmentGraceCard: View {
    @Environment(MfaEnrollmentGateStore.self) private var gate
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    @AppStorage(MfaEnrollmentGateStore.graceDismissedDefaultsKey) private var dismissedDueAt = ""

    var body: some View {
        if MfaEnrollmentGateStore.showsRequiredNotice(
            hasLoaded: gate.hasLoaded,
            isRequired: gate.isRequired,
            isEnforcedByServer: gate.isEnforcedByServer
        ), let baseURL = container?.environment.baseURL {
            AccountNoticeCardContent(
                systemImage: "lock.shield.fill",
                title: Text("mfaEnroll.grace.title"),
                message: requiredMessage,
                actionTitle: "mfaEnroll.grace.action",
                actionIdentifier: "dashboard.mfaRequired.enroll",
                onAction: { openURL(MfaEnrollmentDestination.securitySettingsURL(baseURL: baseURL)) }
            )
        } else if MfaEnrollmentGateStore.showsGraceNotice(
            graceDueAt: gate.graceDueAt,
            isRequired: gate.isRequired,
            dismissedDueAt: dismissedDueAt
        ), let dueAt = gate.graceDueAt, let baseURL = container?.environment.baseURL {
            let date = dueAt.formatted(date: .long, time: .omitted)
            AccountNoticeCardContent(
                systemImage: "lock.shield.fill",
                title: Text("mfaEnroll.grace.title"),
                message: Text("mfaEnroll.grace.body \(date)"),
                actionTitle: "mfaEnroll.grace.action",
                actionIdentifier: "dashboard.mfaGrace.enroll",
                onAction: { openURL(MfaEnrollmentDestination.securitySettingsURL(baseURL: baseURL)) },
                dismissLabel: "mfaEnroll.grace.dismiss",
                onDismiss: { dismissedDueAt = MfaEnrollmentGateStore.graceDismissalToken(dueAt) }
            )
        }
    }

    private var requiredMessage: Text {
        guard let dueAt = gate.requiredSinceDueAt else { return Text("mfaEnroll.required.bodyNoDate") }
        let date = dueAt.formatted(date: .long, time: .omitted)
        return Text("mfaEnroll.required.body \(date)")
    }
}

/// **Befund 7 (server 1.50): the session's fixed end.** A refresh family ends
/// 180 days after sign-in. In its last seven days, once the server has stopped
/// moving `refreshTokenExpiresAt`, the app names the date and offers to sign
/// in again now, at a moment the person chooses, rather than being signed out
/// by a background request later. Not hideable: it resolves itself with the
/// next sign-in.
struct SessionEndingNoticeCard: View {
    @Environment(AuthStore.self) private var authStore
    @State private var endsAt: Date?
    @State private var logoutConfirmation = LogoutConfirmationState()

    var body: some View {
        Group {
            if let endsAt {
                let date = endsAt.formatted(date: .long, time: .omitted)
                AccountNoticeCardContent(
                    systemImage: "clock.badge.exclamationmark",
                    title: Text("session.ending.title \(date)"),
                    message: Text("session.ending.body"),
                    actionTitle: "session.ending.action",
                    actionIdentifier: "dashboard.sessionEnding.signInAgain",
                    onAction: { logoutConfirmation.request() }
                )
            }
        }
        // Read on every appearance: a rotation in between may have moved it.
        .task { endsAt = authStore.sessionEndingSoon() }
        .hlLogoutConfirmation($logoutConfirmation) {
            await authStore.logout()
        }
    }
}

/// The shared card body, without any store, so a test or preview can render
/// it. Same layout as `HealthKitNewReadTypesCardContent`.
struct AccountNoticeCardContent: View {
    let systemImage: String
    let title: Text
    let message: Text
    let actionTitle: LocalizedStringKey
    let actionIdentifier: String
    let onAction: () -> Void
    var dismissLabel: LocalizedStringKey?
    var onDismiss: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HLCard(style: .elevated) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    HStack(alignment: .top) {
                        icon
                        Spacer(minLength: 0)
                        dismissButton
                    }
                    textColumn
                }
            } else {
                HStack(alignment: .top, spacing: HLSpace.md) {
                    icon
                    textColumn
                    Spacer(minLength: 0)
                    dismissButton
                }
            }
        }
    }

    private var icon: some View {
        Image(systemName: systemImage)
            .font(.hlIcon(HLIconSize.lg, weight: .bold))
            .foregroundStyle(.tint)
            .frame(width: 36, height: 36)
            .background(.tint.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: HLRadius.sm, style: .continuous))
            .accessibilityHidden(true)
    }

    private var textColumn: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            title
                .font(.hlHeadline)
                .foregroundStyle(HLText.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            message
                .font(.hlSubhead)
                .foregroundStyle(HLText.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            HLLinkButton(actionTitle, alignment: .leading, action: onAction)
                .accessibilityIdentifier(actionIdentifier)
        }
    }

    @ViewBuilder
    private var dismissButton: some View {
        if let onDismiss, let dismissLabel {
            HLDismissButton(label: dismissLabel, action: onDismiss)
        }
    }
}
