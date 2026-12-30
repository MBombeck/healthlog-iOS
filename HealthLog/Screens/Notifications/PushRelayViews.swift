import SwiftUI

// **#190 — the relay's three surfaces.** Each reads ``PushRelayStore`` from
// the container and renders nothing when the relay has nothing to say, so a
// server without the offer shows the screens exactly as before.

/// Home: the one question for an existing account (the server offered the
/// relay after this account signed in) and the calm line about a disrupted
/// sync. Right after a sign-in the shell asks the same question as a sheet
/// instead. The note after an action that was not carried out stands above
/// them, ``PushRelayRefusedActionSection``.
struct PushRelayDashboardSection: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay {
            if relay.asksRelayQuestion, !relay.asksInSignInFlow {
                PushRelayQuestionCard(relay: relay)
            }
            if relay.asksConsentAgain {
                PushRelayConsentChangedCard(relay: relay)
            }
            if relay.asksOperatorQuestion {
                PushRelayOperatorCard(relay: relay)
            }
            PushRelayDegradedLine()
        }
    }
}

/// Home: the question as the start page's one notice. "Set up" opens the
/// same sheet the shell raises after a sign-in, with the privacy notice; "No"
/// answers for good, like the sheet's "Not now"; closing the sheet only goes
/// back to the card. A question is answered, never swiped away.
struct PushRelayQuestionCard: View {
    let relay: PushRelayStore
    @State private var showsQuestion = false

    /// `notOnThisDevice`: the person already said yes on another device and
    /// only has to say it again here. That comes before what it is good for.
    static func ask(notOnThisDevice: Bool) -> DailyAsk {
        .notice(
            "relay_question",
            title: String(localized: "pushRelay.question.title"),
            line: notOnThisDevice
                ? String(localized: "pushRelay.question.notOnThisDevice")
                : String(localized: "pushRelay.question.body"),
            actionKey: "daily.action.setUp",
            secondaryKey: "admin.pushRelay.question.no",
            stays: true
        )
    }

    var body: some View {
        HomeNoticeCard(
            ask: Self.ask(notOnThisDevice: relay.notOnThisDevice),
            isPending: relay.isWorking,
            onAction: { showsQuestion = true },
            onSecondary: { relay.answerNotNow() }
        )
        .sheet(isPresented: $showsQuestion) {
            PushRelayQuestionSheet(relay: relay, closing: .leavesOpen) { showsQuestion = false }
        }
    }
}

/// **The one question (#190 5.1 (3)), right after sign-in.** The shell raises
/// it once the onboarding (with the notification permission) handed over and
/// the server offers the relay. The dashboard card opens the same sheet.
struct PushRelayQuestionSheet: View {
    /// What closing the sheet without a button means.
    enum Closing: Equatable {
        /// After a sign-in: asked once, so closing is "Not now".
        case answersNotNow
        /// From the card on Home: the question goes on standing there.
        case leavesOpen
    }

    let relay: PushRelayStore
    var closing: Closing = .answersNotNow
    let onAnswered: () -> Void
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        HLSheetScaffold(
            "Notifications",
            size: .content(measuredHeight: contentHeight),
            isBusy: relay.isWorking,
            closeIdentifier: "pushRelay.question.close",
            onClose: close
        ) {
            HLPage {
                PushRelayQuestionContent(relay: relay, onAnswered: onAnswered)
            }
            .hlSheetContentHeight($contentHeight)
        }
        // Where closing is an answer, no swipe skips it.
        .interactiveDismissDisabled(closing == .answersNotNow)
    }

    private func close() {
        Self.close(closing, relay: relay, onAnswered)
    }

    /// What the close button does.
    static func close(_ closing: Closing, relay: PushRelayStore, _ dismiss: () -> Void) {
        if closing == .answersNotNow { relay.answerNotNow() }
        dismiss()
    }
}

/// The question itself: one calm sentence, the relay's privacy notice, two
/// buttons of one size. "Turn on" is one decision for everything: the system
/// notification permission where it was not asked yet, the relay, and Live
/// Activity updates over it. "Not now" answers for this account on this
/// device for good. The full text and the fine switches are in Settings.
struct PushRelayQuestionContent: View {
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    let relay: PushRelayStore
    let onAnswered: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if relay.notOnThisDevice {
                PushRelayNotOnThisDeviceLine()
            }
            Text("pushRelay.question.body")
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
            if let privacy = relay.privacyURL {
                HLLinkButton("Privacy notice", alignment: .leading) { openURL(privacy) }
                    .accessibilityIdentifier("pushRelay.question.privacy")
            }
            HLButtonPair {
                HLButton("Turn on", variant: .primary, isLoading: relay.isWorking) {
                    Task {
                        await container?.turnOnPushRelayFromQuestion()
                        onAnswered()
                    }
                }
                .accessibilityIdentifier("pushRelay.question.turnOn")
            } secondary: {
                HLButton("Not now", variant: .secondary) {
                    relay.answerNotNow()
                    onAnswered()
                }
                .accessibilityIdentifier("pushRelay.question.notNow")
                .disabled(relay.isWorking)
            }
            .padding(.top, HLSpace.xs)
        }
    }
}

/// The relay was on on another device of this account and this one came
/// from its backup: the consent is asked again here.
struct PushRelayNotOnThisDeviceLine: View {
    var body: some View {
        Text("pushRelay.question.notOnThisDevice")
            .hlText(.rowTitle)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("pushRelay.notOnThisDevice")
    }
}

/// The full consent text, behind "Details" in Settings.
struct PushRelayConsentText: View {
    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.xs) {
            Text("""
            So your server can tell you about doses and changes and end the Live Activity, notifications can travel \
            through the HealthLog relay to Apple. The relay is run by the HealthLog project maintainer, not by whoever \
            runs your server.
            """)
            Text("""
            Content is encrypted so that only this device can read it. The relay and Apple can still see when your \
            server sends you something, which can show when you take medication. Apple can link these times to your \
            Apple Account.
            """)
            // Contract 1.2: a device the server reminds gets those reminders
            // through the relay too; only the ones it plans itself stay local.
            Text("pushRelay.consent.reminders")
        }
        .hlText(.rowSubtitle)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The switch for Live Activity start and update over the relay, with the
/// one sentence that is its consent.
struct PushRelayLiveActivityToggle: View {
    @Binding var isOn: Bool
    var isBusy = false
    /// Locked until the signed consent of #191 is specified.
    var isEnabled = true
    let accessibilityID: String

    var body: some View {
        HLSettingsToggleRow(
            title: "Live Activity updates through the relay",
            description: "The relay and Apple can see when a dose is due.",
            isOn: $isOn,
            isBusy: isBusy,
            isEnabled: isEnabled,
            accessibilityID: accessibilityID
        )
    }
}

/// The calm notice about doses from other devices (#190 5.6), on Home and on
/// the medication screen. It guards against taking a dose twice: opening
/// HealthLog reads the doses anew (``AppContainer/checkMedicationFreshness()``),
/// so that is what it asks for. No button, and it cannot be put away.
struct PushRelayDegradedLine: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay, relay.showsDegradedLine {
            HomeNoticeCard(ask: PushRelayCopy.degraded(capability: relay.capability))
        }
    }
}

/// `push.device.intakeSync` when it is not `ok`: one quiet line that says
/// what it means. Nothing while the sync works.
struct PushIntakeSyncLine: View {
    let device: RelayCapability.Device?

    var body: some View {
        if let text = PushRelayCopy.intakeSync(device) {
            Text(text)
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("pushRelay.intakeSync.line")
        }
    }
}

/// **An action in a notification that was not carried out**, as the start
/// page's one notice. The title says what did not happen, the line what to do.
/// For a dose the button leads to it instead of only putting the notice away.
struct PushRelayRefusedActionCard: View {
    let action: RefusedNotificationAction
    let onAction: () -> Void
    let onClose: () -> Void

    static func ask(_ action: RefusedNotificationAction) -> DailyAsk {
        switch action {
        case .dose:
            .notice(
                "refused_action",
                title: String(localized: "pushRelay.refusedAction.dose.title"),
                line: String(localized: "pushRelay.refusedAction.dose.body"),
                actionKey: "daily.action.open"
            )
        case .snooze:
            .notice(
                "refused_action",
                title: String(localized: "pushRelay.refusedAction.snooze.title"),
                line: String(localized: "pushRelay.refusedAction.snooze.body")
            )
        case .other:
            .notice(
                "refused_action",
                title: String(localized: "pushRelay.refusedAction.title"),
                line: String(localized: "pushRelay.refusedAction.body")
            )
        }
    }

    var body: some View {
        HomeNoticeCard(ask: Self.ask(action), onAction: onAction, onHide: onClose)
    }
}

/// Home, before every other notice: something was asked for in a
/// notification and not done, and an open dose waits for nobody.
struct PushRelayRefusedActionSection: View {
    /// Opens today's intakes, the page a dose is entered on.
    let onShowIntakes: () -> Void
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay, let action = relay.refusedAction {
            PushRelayRefusedActionCard(action: action) {
                relay.refusedAction = nil
                if action == .dose { onShowIntakes() }
            } onClose: {
                relay.refusedAction = nil
            }
        }
    }
}

enum PushRelayCopy {
    /// The notice about late doses. `relay.since` is when the RELAY's state
    /// last changed, so it names the start of a disruption only while that
    /// state is not `ok`; a device whose intake sync alone is degraded gets
    /// the line without a time. A start that is not today carries its date
    /// (device zone).
    static func degraded(capability: RelayCapability, now: Date = .now) -> DailyAsk {
        let line = if let since = degradedSinceLabel(capability: capability, now: now) {
            String(localized: "pushRelay.degraded.since \(since)")
        } else {
            String(localized: "pushRelay.degraded.body")
        }
        return .notice(
            "late_doses",
            title: String(localized: "pushRelay.degraded.title"),
            line: line,
            actionKey: nil,
            stays: true
        )
    }

    /// The line about `push.device.intakeSync` in the settings: what is not
    /// well and what it means for this device. `nil` while it is `ok`, so a
    /// sync that works shows nothing.
    static func intakeSync(_ device: RelayCapability.Device?) -> LocalizedStringKey? {
        guard let device, device.intakeSync != .ok else { return nil }
        return switch device.intakeSyncReason {
        case .relay: "pushRelay.intakeSync.relay"
        case .intakeRecordedDropped: "pushRelay.intakeSync.intakeRecordedDropped"
        case .alertUnconfirmed: "pushRelay.intakeSync.alertUnconfirmed"
        case nil: "pushRelay.intakeSync.degraded"
        }
    }

    /// Since when, `nil` where no start may be named.
    static func degradedSinceLabel(capability: RelayCapability, now: Date = .now) -> String? {
        guard capability.state != .ok, let since = capability.since, since <= now else { return nil }
        return Calendar.current.isDate(since, inSameDayAs: now) ? HLTimeFormat.time(since) : HLDateFormat.dateTime(since)
    }
}

/// Settings > Notifications: the switch, kept available after the question.
/// Short like the question; the full consent text sits behind "Details".
struct PushRelaySettingsCard: View {
    @Environment(\.appContainer) private var container
    @Environment(\.openURL) private var openURL
    @State private var showsDetails = false

    var body: some View {
        PushDeviceSignedInElsewhereNotice()
        if let relay = container?.pushRelay, relay.showsSettings {
            HLCard("pushRelay.question.title") {
                if relay.capability.asksOperator {
                    PushRelayOperatorRow()
                }
                if relay.capability.isUsable || relay.isOn {
                    HLSettingsToggleRow(
                        title: "Send through the HealthLog relay",
                        description: "pushRelay.question.body",
                        isOn: Binding(
                            get: { relay.isOn },
                            set: { on in
                                Task {
                                    if on {
                                        // No relay in the demo: a short notice instead.
                                        guard !DemoNotice.intercept() else { return }
                                        // The same consent as the question's "Turn on".
                                        await relay.turnOn(liveActivityUpdates: true)
                                    } else {
                                        await relay.turnOff(reason: .person)
                                    }
                                }
                            }
                        ),
                        isBusy: relay.isWorking,
                        accessibilityID: "pushRelay.settings.toggle"
                    )
                }
                if relay.notOnThisDevice, !relay.isOn {
                    PushRelayNotOnThisDeviceLine()
                }
                // Only while it can be switched: a locked switch next to an
                // off relay read as broken (device test 319).
                if relay.liveActivityUpdatesAvailable {
                    PushRelayLiveActivityToggle(
                        isOn: Binding(
                            get: { relay.liveActivityUpdatesOn },
                            set: { on in Task { await relay.setLiveActivityUpdates(on) } }
                        ),
                        isBusy: relay.isWorking,
                        accessibilityID: "pushRelay.settings.liveActivity"
                    )
                }
                if relay.capability.isUsable || relay.isOn {
                    HStack(spacing: HLSpace.md) {
                        if let privacy = relay.privacyURL {
                            HLLinkButton("Privacy notice", alignment: .leading) { openURL(privacy) }
                                .accessibilityIdentifier("pushRelay.settings.privacy")
                        }
                        HLLinkButton("pushRelay.settings.details", alignment: .leading, isExpanded: showsDetails) {
                            showsDetails.toggle()
                        }
                        .accessibilityIdentifier("pushRelay.settings.details")
                    }
                    if showsDetails {
                        // The consent text is bound to its version and says
                        // "relay"; everything around it says "delivery
                        // service". This line says that both are one.
                        Text("pushRelay.settings.sameService")
                            .hlText(.rowSubtitle)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pushRelay.settings.sameService")
                        PushRelayConsentText()
                    }
                }
                PushIntakeSyncLine(device: relay.capability.device)
                if relay.isOn, relay.needsReconnect {
                    Text("This device needs to connect to the relay again, for example after a restore.")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                    HLSettingsActionRow(icon: "arrow.clockwise", title: "Connect again", presents: .confirm) {
                        Task { await relay.reconnect() }
                    }
                    .accessibilityIdentifier("pushRelay.settings.reconnect")
                }
                if relay.unavailable == .otherRelay {
                    Text("Your server uses a different relay than this app, so the relay is not available here.")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if relay.unavailable == .blocked {
                    Text("The relay can no longer reach this device for this server. Reinstalling HealthLog brings it back.")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if relay.deviceLimitReached, !relay.isOn {
                    Text(
                        "Five devices of this account already use the relay. HealthLog turned it off on this device; reminders work as before."
                    )
                    .hlText(.rowSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if relay.operatorTurnedOff, !relay.isOn {
                    Text("Your server no longer offers the relay. HealthLog turned it off on this device; reminders work as before.")
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Advanced diagnostics: the state, the instance id for an abuse report, and
/// the stop that works while the server does not answer.
struct PushRelayDiagnosticsCard: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay, relay.isOn || relay.capability.offered || relay.capability.seals {
            HLCard("Relay", footer: "Stop pushes from this server works even when the server does not respond.", layout: .rows) {
                HLSettingsRow(
                    icon: "lock",
                    title: "Encrypted pushes",
                    value: relay.capability.sealsForThisDevice ? String(localized: "On") : String(localized: "Off")
                )
                HLSettingsRow(icon: "dot.radiowaves.up.forward", title: "State", value: PushRelayDiagnostics.stateLabel(relay))
                PushIntakeSyncLine(device: relay.capability.device)
                if let instance = relay.capability.instanceId {
                    HLSettingsRow(icon: "number", title: "Instance", value: instance)
                }
                HLSettingsRow(
                    icon: "envelope.badge",
                    title: "Opened envelopes",
                    value: PushRelayDiagnostics.receiptsLabel(relay.receiptCounts)
                )
                if relay.isOn {
                    HLSettingsActionRow(
                        icon: "hand.raised",
                        title: "Stop pushes from this server",
                        role: .standard,
                        presents: .confirm
                    ) {
                        Task { await relay.stopPushesFromThisServer() }
                    }
                    .accessibilityIdentifier("pushRelay.diagnostics.stop")
                }
            }
        }
    }
}

/// The relay row of the sync diagnostics, with the local push counters:
/// received, opened and discarded per class, the last delivery and, when the
/// server sends it, the remaining quota. Nothing here leaves the device.
struct PushRelaySyncDiagnosticsRow: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay {
            if relay.isOn || relay.capability.offered || relay.capability.seals {
                HLSettingsStatRow(label: Text("Push relay"), value: PushRelayDiagnostics.stateLabel(relay), tint: HLText.secondary)
            }
            let snapshot = relay.deliveryCounters.snapshot()
            ForEach(PushDeliveryCounters.PushClass.allCases, id: \.self) { pushClass in
                HLSettingsStatRow(
                    label: Text(PushRelayDiagnostics.classLabel(pushClass)),
                    value: PushRelayDiagnostics.countsLabel(snapshot, pushClass),
                    tint: HLText.secondary
                )
            }
            HLSettingsStatRow(
                label: Text("push.diag.last_delivery"),
                value: snapshot.lastDeliveryAt.map { $0.formatted(.relative(presentation: .named)) }
                    ?? String(localized: "push.diag.never"),
                tint: HLText.secondary
            )
        }
    }
}

enum PushRelayDiagnostics {
    @MainActor
    static func stateLabel(_ relay: PushRelayStore) -> String {
        guard relay.isOn else {
            return relay.capability.offered ? String(localized: "Offered, off") : String(localized: "Off")
        }
        if relay.capability.isDegraded { return String(localized: "Disrupted") }
        switch relay.capability.device?.relayState ?? .none {
        case .bound: return String(localized: "On")
        case .rebindNeeded, .none: return String(localized: "Connecting")
        case .conflict: return String(localized: "Confirming this device")
        }
    }

    static func classLabel(_ pushClass: PushDeliveryCounters.PushClass) -> LocalizedStringKey {
        switch pushClass {
        case .alert: "push.diag.class.alert"
        case .silent: "push.diag.class.silent"
        case .liveActivity: "push.diag.class.live_activity"
        }
    }

    /// "12 received, 11 opened, 1 discarded".
    static func countsLabel(_ snapshot: PushDeliveryCounters.Snapshot, _ pushClass: PushDeliveryCounters.PushClass) -> String {
        String(
            format: String(localized: "push.diag.counts"),
            snapshot.count(.received, pushClass),
            snapshot.count(.opened, pushClass),
            snapshot.count(.discarded, pushClass)
        )
    }

    static func receiptsLabel(_ counts: [RelayPushClass: Int]) -> String {
        let alert = counts[.alert] ?? 0
        let silent = counts[.silent] ?? 0
        return String(format: String(localized: "%lld visible, %lld silent"), alert, silent)
    }
}
