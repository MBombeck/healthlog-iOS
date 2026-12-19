import SwiftUI

// **#190 — the relay's three surfaces.** Each reads ``PushRelayStore`` from
// the container and renders nothing when the relay has nothing to say, so a
// server without the offer shows the screens exactly as before.

/// Home: the one question for an existing account (the server offered the
/// relay after this account signed in), the calm line about a disrupted
/// sync, and the note after a tap the server did not confirm. Right after a
/// sign-in the shell asks the same question as a sheet instead.
struct PushRelayDashboardSection: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay {
            if relay.asksRelayQuestion, !relay.asksInSignInFlow {
                HLCard(style: .elevated) {
                    VStack(alignment: .leading, spacing: HLSpace.sm) {
                        Text("Notifications from your server")
                            .hlText(.cardTitle)
                        PushRelayQuestionContent(relay: relay, onAnswered: {})
                    }
                }
            }
            if relay.asksConsentAgain {
                PushRelayConsentChangedCard(relay: relay)
            }
            if relay.asksOperatorQuestion {
                PushRelayOperatorCard(relay: relay)
            }
            if relay.unverifiedTapNotice {
                PushRelayNoticeLine(
                    text: "This notification was not confirmed by your server, so HealthLog did nothing.",
                    systemImage: "questionmark.circle"
                ) { relay.unverifiedTapNotice = false }
            }
            if relay.showsDegradedLine {
                PushRelayNoticeLine(
                    text: PushRelayCopy.degraded(capability: relay.capability),
                    systemImage: "arrow.triangle.2.circlepath"
                )
            }
        }
    }
}

/// **The one question (#190 5.1 (3)), right after sign-in.** The shell raises
/// it once the onboarding (with the notification permission) handed over and
/// the server offers the relay. Same content as the dashboard card.
struct PushRelayQuestionSheet: View {
    let relay: PushRelayStore
    let onAnswered: () -> Void
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        HLSheetScaffold(
            "Notifications from your server",
            size: .content(measuredHeight: contentHeight),
            isBusy: relay.isWorking,
            closeIdentifier: "pushRelay.question.close",
            onClose: answerNotNow
        ) {
            HLPage {
                PushRelayQuestionContent(relay: relay, onAnswered: onAnswered)
            }
            .hlSheetContentHeight($contentHeight)
        }
        // A required answer: no swipe skips it.
        .interactiveDismissDisabled(true)
    }

    /// The close button answers like "Not now".
    private func answerNotNow() {
        relay.answerNotNow()
        onAnswered()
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

/// The calm line on the medication screen (#190 5.6), the same as on Home.
struct PushRelayDegradedLine: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let relay = container?.pushRelay, relay.showsDegradedLine {
            PushRelayNoticeLine(
                text: PushRelayCopy.degraded(capability: relay.capability),
                systemImage: "arrow.triangle.2.circlepath"
            )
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

/// One quiet line with an optional close button.
struct PushRelayNoticeLine: View {
    let text: LocalizedStringKey
    let systemImage: String
    var onClose: (() -> Void)?

    var body: some View {
        HLCard {
            HStack(alignment: .firstTextBaseline, spacing: HLSpace.sm) {
                Image(systemName: systemImage)
                    .hlText(.rowSubtitle)
                    .accessibilityHidden(true)
                Text(text)
                    .hlText(.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let onClose {
                    HLIconButton(systemImage: "xmark", label: HLControlWord.close.key, action: onClose)
                }
            }
        }
    }
}

enum PushRelayCopy {
    /// The calm line's text. `relay.since` is when the RELAY's state last
    /// changed, so it names the start of a disruption only while that state is
    /// not `ok`; a device whose intake sync alone is degraded gets the line
    /// without a time. A start that is not today carries its date (device zone).
    static func degraded(capability: RelayCapability, now: Date = .now) -> LocalizedStringKey {
        degraded(since: capability.state == .ok ? nil : capability.since, now: now)
    }

    static func degraded(since: Date?, now: Date = .now) -> LocalizedStringKey {
        guard let since, since <= now else {
            return "Sync with your other devices is disrupted. Check HealthLog before taking a dose."
        }
        let time = Calendar.current.isDate(since, inSameDayAs: now)
            ? HLTimeFormat.time(since)
            : HLDateFormat.dateTime(since)
        return "Sync with your other devices is disrupted since \(time). Check HealthLog before taking a dose."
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

    /// The same decision as a plain value, for tests.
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
            HLCard("Notifications from your server") {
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
