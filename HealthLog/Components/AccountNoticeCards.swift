import SwiftUI

// The two account notices of the dashboard's day column (BUGHUNT-2-AUTH,
// Befund 6 and 7). Each self-hides and stands as a row of the ask card: the
// second factor as a notice (``HomeNoticeCard``), the session's end as an ask
// with "Later" for the day.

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
            HomeNoticeCard(ask: Self.required(since: gate.requiredSinceDueAt)) {
                openURL(MfaEnrollmentDestination.securitySettingsURL(baseURL: baseURL))
            }
        } else if MfaEnrollmentGateStore.showsGraceNotice(
            graceDueAt: gate.graceDueAt,
            isRequired: gate.isRequired,
            dismissedDueAt: dismissedDueAt
        ), let dueAt = gate.graceDueAt, let baseURL = container?.environment.baseURL {
            HomeNoticeCard(
                ask: Self.grace(until: dueAt),
                onAction: { openURL(MfaEnrollmentDestination.securitySettingsURL(baseURL: baseURL)) },
                onHide: { dismissedDueAt = MfaEnrollmentGateStore.graceDismissalToken(dueAt) }
            )
        }
    }

    static func grace(until dueAt: Date) -> DailyAsk {
        let date = dueAt.formatted(date: .long, time: .omitted)
        return .notice(
            "second_factor",
            title: String(localized: "mfaEnroll.grace.title"),
            line: String(localized: "mfaEnroll.grace.body \(date)"),
            actionKey: "daily.action.setUp"
        )
    }

    static func required(since dueAt: Date?) -> DailyAsk {
        let line = if let dueAt {
            String(localized: "mfaEnroll.required.body \(dueAt.formatted(date: .long, time: .omitted))")
        } else {
            String(localized: "mfaEnroll.required.bodyNoDate")
        }
        return .notice(
            "second_factor",
            title: String(localized: "mfaEnroll.grace.title"),
            line: line,
            actionKey: "daily.action.setUp",
            stays: true
        )
    }
}

/// **Befund 7 (server 1.50): the session's fixed end.** A refresh family ends
/// 180 days after sign-in. In its last fourteen days (#307), once the
/// server has stopped moving `refreshTokenExpiresAt`, the app names the date
/// and offers to sign in again now, at a moment the person chooses, rather
/// than being signed out by a background request later. Signing in again
/// still means signing out first, which also stops the reminders until the
/// person is back; the question before it says so. A row of the ask card
/// (``TodayAsksCard``) with "Later" for the day; the next sign-in resolves it.
struct SessionEndingNoticeCard: View {
    /// Read by the screen (``AuthStore/sessionEndingSoon(now:)``): a `.task`
    /// here would hang on a card that draws nothing yet, and never run.
    let endsAt: Date?
    @Environment(AuthStore.self) private var authStore
    /// When "Later" was tapped, as seconds since the reference date.
    @AppStorage("sessionEndingPutOffAt") private var putOffAt = 0.0
    @State private var logoutConfirmation = LogoutConfirmationState()

    var body: some View {
        if let endsAt, !Self.isPutOff(at: putOffAt) {
            TodayAsksCard(asks: [Self.ask(endsAt: endsAt)], group: .notice) { _, action in
                if case .later = TodayAskRoute.resolve(action) {
                    putOffAt = Date.now.timeIntervalSinceReferenceDate
                } else {
                    logoutConfirmation.request()
                }
            }
            .hlLogoutConfirmation($logoutConfirmation, reason: .signInAgain) {
                await authStore.logout()
            }
        }
    }

    static func ask(endsAt: Date) -> DailyAsk {
        let date = HLDateFormat.date(endsAt, style: .long)
        return DailyAsk(
            kind: "session_ending",
            tier: "due",
            itemKey: "session_ending",
            title: String(localized: "session.ending.title \(date)"),
            body: String(localized: "session.ending.body"),
            actions: [
                .init(labelKey: "daily.action.signIn", intent: "session.signIn", href: nil),
                .init(labelKey: "daily.action.later", intent: TodayAskRoute.laterPrefix + "session_ending", href: nil)
            ]
        )
    }

    /// "Later" holds for the rest of the day it was tapped on.
    static func isPutOff(at seconds: Double, now: Date = .now, calendar: Calendar = .current) -> Bool {
        seconds > 0 && calendar.isDate(Date(timeIntervalSinceReferenceDate: seconds), inSameDayAs: now)
    }
}
