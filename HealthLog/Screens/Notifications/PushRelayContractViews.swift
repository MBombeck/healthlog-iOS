import SwiftUI

// **Contract 1.49.0: what the relay surfaces say on top of the question.**
// The consent text changed, an admin has the relay decision open, another
// account still holds this device, and the server's own view of this
// device's pushes. Each renders nothing when it has nothing to say.

/// Home: the consent text changed since the person accepted it. The relay
/// stays on until they decline (contract 1.2). A consent is answered, never
/// swiped away: the notice opens the sheet with the two answers.
struct PushRelayConsentChangedCard: View {
    let relay: PushRelayStore
    @State private var showsConsent = false

    static var ask: DailyAsk {
        .notice(
            "relay_consent",
            title: String(localized: "pushRelay.consentChanged.title"),
            line: String(localized: "pushRelay.consentChanged.line"),
            actionKey: "daily.action.viewMilestone",
            stays: true
        )
    }

    var body: some View {
        HomeNoticeCard(ask: Self.ask, isPending: relay.isWorking, onAction: { showsConsent = true })
            .sheet(isPresented: $showsConsent) {
                PushRelayConsentChangedSheet(relay: relay) { showsConsent = false }
            }
    }
}

/// The changed consent text with its privacy notice and the two answers.
struct PushRelayConsentChangedSheet: View {
    @Environment(\.openURL) private var openURL
    let relay: PushRelayStore
    let onClose: () -> Void
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        HLSheetScaffold(
            "Notifications",
            size: .content(measuredHeight: contentHeight),
            isBusy: relay.isWorking,
            closeIdentifier: "pushRelay.consentChanged.close",
            onClose: close
        ) {
            HLPage {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    Text("pushRelay.consentChanged.body")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                    if let privacy = relay.privacyURL {
                        HLLinkButton("Privacy notice", alignment: .leading) { openURL(privacy) }
                            .accessibilityIdentifier("pushRelay.consentChanged.privacy")
                    }
                    HLButtonPair {
                        HLButton("pushRelay.consentChanged.keep", variant: .primary, isLoading: relay.isWorking) {
                            Task {
                                await relay.acceptConsentText()
                                onClose()
                            }
                        }
                        .accessibilityIdentifier("pushRelay.consentChanged.keep")
                    } secondary: {
                        HLButton("pushRelay.consentChanged.turnOff", variant: .secondary) {
                            Task {
                                await relay.turnOff(reason: .person)
                                onClose()
                            }
                        }
                        .accessibilityIdentifier("pushRelay.consentChanged.turnOff")
                        .disabled(relay.isWorking)
                    }
                    .padding(.top, HLSpace.xs)
                }
            }
            .hlSheetContentHeight($contentHeight)
        }
    }

    private func close() {
        onClose()
    }
}

/// Home, once: an admin whose server can use the relay and has not decided.
/// The decision is made on the web, the admin routes take no app sign-in.
struct PushRelayOperatorCard: View {
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    let relay: PushRelayStore

    static var ask: DailyAsk {
        .notice(
            "relay_operator",
            title: String(localized: "pushRelay.question.title"),
            line: String(localized: "pushRelay.operator.line"),
            actionKey: "daily.action.open"
        )
    }

    var body: some View {
        HomeNoticeCard(
            ask: Self.ask,
            onAction: {
                relay.answerOperatorQuestion()
                if let url = PushRelayAdminPage.url(server: container?.environment.baseURL) { openURL(url) }
            },
            onHide: { relay.answerOperatorQuestion() }
        )
    }
}

/// The web admin start page, where the relay question is answered.
enum PushRelayAdminPage {
    static func url(server: URL?) -> URL? {
        server?.appendingPathComponent("admin")
    }
}

/// Settings > Notifications, for the admin as long as the decision is open.
struct PushRelayOperatorRow: View {
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL

    var body: some View {
        Text("pushRelay.operator.body")
            .hlText(.rowSubtitle)
            .fixedSize(horizontal: false, vertical: true)
        if let url = PushRelayAdminPage.url(server: container?.environment.baseURL) {
            HLLinkButton("pushRelay.operator.open", alignment: .leading) { openURL(url) }
                .accessibilityIdentifier("pushRelay.settings.operator")
        }
    }
}

/// Settings > Notifications: the server refused this device's registration
/// because another account is still signed in on it (`409`, contract 1.3).
struct PushDeviceSignedInElsewhereNotice: View {
    @Environment(\.appContainer) private var container

    static var ask: DailyAsk {
        .notice(
            "signed_in_elsewhere",
            title: String(localized: "push.signedInElsewhere.title"),
            line: String(localized: "push.signedInElsewhere"),
            actionKey: nil,
            stays: true
        )
    }

    var body: some View {
        if container?.pushRelay.signedInElsewhere == true {
            HomeNoticeCard(ask: Self.ask)
        }
    }
}

/// Advanced diagnostics: what the server says about this device's pushes.
/// Nothing while the server does not report the key or does not answer.
struct PushServerDiagnosticsCard: View {
    /// Read by the screen (``PushServerDiagnosticsRead``).
    let diagnostics: PushServerDiagnostics?

    var body: some View {
        if let diagnostics {
            HLCard("push.serverdiag.title", layout: .rows) {
                if let reminder = diagnostics.medicationReminder {
                    HLSettingsRow(
                        icon: "bell",
                        title: "push.serverdiag.reminders",
                        value: PushServerDiagnosticsCopy.reminder(reminder)
                    )
                }
                if let used = diagnostics.budget?.usedInWindow {
                    HLSettingsRow(
                        icon: "moon.zzz",
                        title: "push.serverdiag.silent",
                        value: PushServerDiagnosticsCopy.budget(used: used, limit: diagnostics.budget?.limit)
                    )
                }
                if let alert = diagnostics.lastDelivery?.alert {
                    HLSettingsRow(
                        icon: "paperplane",
                        title: "push.serverdiag.last",
                        value: PushServerDiagnosticsCopy.verdict(alert.verdict)
                    )
                }
                if let problem = diagnostics.relayProblem {
                    HLSettingsRow(
                        icon: "exclamationmark.triangle",
                        title: "Relay",
                        value: PushServerDiagnosticsCopy.problem(problem)
                    )
                }
            }
        }
    }
}

/// The one request behind ``PushServerDiagnosticsCard``, when the screen
/// opens. It hangs on the screen: the card draws nothing until the answer is
/// in, and a `.task` on an empty view never runs.
struct PushServerDiagnosticsRead: ViewModifier {
    @Binding var diagnostics: PushServerDiagnostics?
    @Environment(\.appContainer) private var container
    /// Observed through ``ObservedDefaultsString``, not `@AppStorage`: the
    /// dotted key ran the card on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    func body(content: Content) -> some View {
        content.task { await load() }
    }

    private func load() async {
        guard ServerFeatureKeys.isOpen(.deviceDiagnostics, in: featureKeys), let api = container?.api else { return }
        let request: APIRequest<PushServerDiagnostics> = .get("/api/devices/me/push-diagnostics")
        diagnostics = try? await api.send(request)
    }
}

enum PushServerDiagnosticsCopy {
    static func reminder(_ reminder: PushServerDiagnostics.Reminder) -> String {
        guard reminder.remindsLocally else { return String(localized: "push.serverdiag.reminders.server") }
        guard let until = reminder.localUntilDate else { return String(localized: "push.serverdiag.reminders.device") }
        return String(format: String(localized: "push.serverdiag.reminders.device_until"), HLDateFormat.dayMonth(until))
    }

    /// "2 of 6"; over the server's own key there is no cap, so only the count.
    static func budget(used: Int, limit: Int?) -> String {
        guard let limit else { return used.formatted() }
        return String(format: String(localized: "push.serverdiag.silent.of"), used, limit)
    }

    static func verdict(_ verdict: PushServerDiagnostics.Delivery.Verdict) -> String {
        switch verdict {
        case .delivered: String(localized: "push.serverdiag.outcome.delivered")
        case .waiting(nil): String(localized: "push.serverdiag.outcome.waiting")
        case let .waiting(reason?): String(format: String(localized: "push.serverdiag.outcome.waiting_on"), reason)
        case .notDelivered: String(localized: "push.serverdiag.outcome.failed")
        case .skipped: String(localized: "push.serverdiag.outcome.skipped")
        }
    }

    static func problem(_ problem: PushServerDiagnostics.RelayProblem) -> String {
        switch problem {
        case .maintenance: String(localized: "push.serverdiag.relay.maintenance")
        case .paused: String(localized: "push.serverdiag.relay.paused")
        case .other: String(localized: "push.serverdiag.relay.problem")
        }
    }
}
