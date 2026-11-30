import SwiftUI

/// Settings › Notifications › Email: the address reminders go to, the
/// switch and a test mail. The same build as the ntfy, Telegram and webhook
/// cards beside it: switch, field, save and test as one pair, then the
/// outcome of the last action.
///
/// The parent mounts it only while the server says the operator configured
/// SMTP (``EmailChannelStore/showsCard``). The mail server is the
/// operator's; the address is all the person enters here.
struct EmailChannelCard: View {
    @Environment(EmailChannelStore.self) private var store

    @State private var enabled = false
    @State private var recipient = ""
    /// Whether the fields were filled from the server's answer, so a later
    /// answer (after a save) does not overwrite what the person is typing.
    @State private var hydrated = false
    @State private var testTick = 0

    var body: some View {
        HLCard("notifications.email.title") {
            HLSettingsToggleRow(
                title: "notifications.email.enable",
                description: nil,
                isOn: $enabled,
                accessibilityID: "notifications.email.enableToggle"
            )

            if enabled {
                HLTextField(title: String(localized: "notifications.email.recipient"), text: $recipient, kind: .email)
                    .accessibilityIdentifier("notifications.email.recipientField")

                if let invalid = Self.validationMessage(enabled: enabled, recipient: recipient) {
                    Text(invalid)
                        .hlText(.rowStatus, status: HLColor.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("notifications.email.validation")
                }
            }

            // Save and test belong together, as on the other channel cards;
            // without a channel to test, save stands alone.
            if enabled {
                HLButtonPair {
                    saveButton
                } secondary: {
                    HLButton(
                        "notifications.channel.test",
                        systemImage: "paperplane",
                        variant: .secondary,
                        isLoading: store.isWorking
                    ) {
                        Task { await test() }
                    }
                    .disabled(store.isWorking || !Self.canTest(saved: store.config, enabled: enabled, recipient: recipient))
                    .accessibilityIdentifier("notifications.email.testButton")
                }
            } else {
                saveButton
            }

            if store.testSucceeded {
                HLIconTextRow(icon: "checkmark.seal.fill", "notifications.email.test.sent")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("notifications.email.testOk")
            }

            if let failure = store.testFailure {
                HLFormErrorText(Self.failureSentence(failure))
                    .accessibilityIdentifier("notifications.email.testFailure")
            }

            if let error = store.error {
                Text(error.userFacingDescription)
                    .hlText(.rowStatus, status: HLColor.statusBad)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("notifications.email.error")
            }
        }
        .accessibilityIdentifier("notifications.email.card")
        .onAppear { hydrate() }
        .onChange(of: store.config) { hydrate() }
        .sensoryFeedback(.success, trigger: testTick)
    }

    private var saveButton: some View {
        HLButton("notifications.channel.save", variant: .secondary, isLoading: store.isWorking) {
            Task { await store.save(recipient: Self.trimmed(recipient), enabled: enabled) }
        }
        .disabled(store.isWorking || Self.validationMessage(enabled: enabled, recipient: recipient) != nil)
        .accessibilityIdentifier("notifications.email.saveButton")
    }

    // MARK: - Rules

    nonisolated static func trimmed(_ recipient: String) -> String {
        recipient.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The server's rule: switched on needs an address. Whether the address
    /// is well formed is the server's to say (422).
    nonisolated static func validationMessage(enabled: Bool, recipient: String) -> String? {
        guard enabled, trimmed(recipient).isEmpty else { return nil }
        return String(localized: "notifications.email.validation.required")
    }

    /// The test goes to the address the server holds, so it is offered only
    /// once what the fields show is what was saved.
    nonisolated static func canTest(saved: EmailChannelConfig?, enabled: Bool, recipient: String) -> Bool {
        guard let saved, saved.enabled, enabled, !saved.recipient.isEmpty else { return false }
        return saved.recipient == trimmed(recipient)
    }

    /// Why the test mail failed: the mail server's part in plain words and
    /// its SMTP reply code when it sent one.
    static func failureSentence(_ failure: NotificationChannelTestFailure) -> String {
        let reason = switch failure.reason {
        case .credentialsRejected: String(localized: "notifications.email.testFailure.credentialsRejected")
        case .upstreamRejected: String(localized: "notifications.email.testFailure.upstreamRejected")
        case .upstreamError: String(localized: "notifications.email.testFailure.upstreamError")
        case .timeout: String(localized: "notifications.email.testFailure.timeout")
        case .connectionFailed: String(localized: "notifications.email.testFailure.connectionFailed")
        default: String(localized: "notifications.channel.testFailure.unknown")
        }
        guard let smtp = failure.smtpCode else { return reason }
        return reason + " " + String(localized: "notifications.channel.testFailure.smtpCode \(smtp)")
    }

    private func hydrate() {
        guard !hydrated, let config = store.config else { return }
        enabled = config.enabled
        recipient = config.recipient
        hydrated = true
    }

    private func test() async {
        await store.sendTest()
        if store.testSucceeded { testTick &+= 1 }
    }
}
