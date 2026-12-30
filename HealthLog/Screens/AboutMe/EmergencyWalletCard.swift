import SwiftUI
#if canImport(PassKit) && canImport(UIKit)
    import PassKit
    import UIKit
#endif

/// **The emergency card in Apple Wallet (#193, server 1.50.0).**
///
/// The pass is made on the web (a fresh proof, a browser session); here it is
/// added, viewed and kept current. Apple's own button adds it on a tap, an
/// installed pass opens in Wallet, and a withdrawn one is offered for removal
/// once (HIG: Wallet, "always ask before removing a pass"). Renders nothing
/// without the features key or when the server says nothing for this record.
struct EmergencyWalletCard: View {
    @Bindable var store: EmergencyWalletStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        // The read is not here: a card that is still away starts none
        // (``EmergencyWalletLoad``).
        content
            // R13-A1: the shared destructive carrier. Both of its buttons
            // answer, so the dismissal itself records nothing (SwiftUI may
            // clear the binding before the destructive action runs).
            .hlConfirmDestructive(
                Text("emergencyCard.appleWallet.removeTitle"),
                presenting: Binding(get: { store.removalPrompt }, set: { _ in }),
                message: { _ in Text("emergencyCard.appleWallet.removeBody") },
                confirm: Text("Remove"),
                cancel: Text("emergencyCard.appleWallet.keep"),
                onCancel: { store.answerRemoval(remove: false) },
                action: { _ in store.answerRemoval(remove: true) }
            )
            .alert(
                "emergencyCard.appleWallet.relay.title",
                isPresented: Binding(
                    get: { store.relayDialog != nil },
                    set: { shown in if !shown { store.relayDialog = nil } }
                ),
                presenting: store.relayDialog
            ) { dialog in
                if dialog.offersTurnOn {
                    Button("emergencyCard.appleWallet.relay.notNow", role: .cancel) {
                        Task { await store.relayDialogDeclined() }
                    }
                    Button("admin.pushRelay.enable") {
                        if let url = store.relayDialogTurnOn() { openURL(url) }
                    }
                } else {
                    Button("Close", role: .cancel) {
                        Task { await store.relayDialogDeclined() }
                    }
                }
            } message: { dialog in
                Text(dialog.offersTurnOn ? "admin.pushRelay.question.body" : "emergencyCard.appleWallet.relay.askAdmin")
            }
        #if canImport(PassKit) && canImport(UIKit)
            .sheet(item: $store.preparedAdd, onDismiss: store.addSheetFinished) { prepared in
                if let pass = prepared.pass {
                    WalletAddPassesController(pass: pass) { store.addSheetFinished() }
                        .ignoresSafeArea()
                }
            }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch store.presentation {
        case .hidden:
            EmptyView()
        case let .createOnWeb(url, gate, note):
            HLCard("emergencyCard.title", subtitle: "emergencyCard.appleWallet.lead", layout: .rows) {
                HLSettingsActionRow(
                    icon: "safari",
                    title: "emergencyCard.appleWallet.createOnWeb",
                    // Behind the relay gate the tap explains in a dialog.
                    presents: gate == .open ? .external : .confirm
                ) {
                    if gate == .open { openURL(url) } else { store.gatedActionTapped() }
                }
                .disabled(gate == .relayNotReady)
                .accessibilityIdentifier("aboutMe.emergencyWallet.createOnWeb")
                gateLines(gate: gate, note: note)
            }
            .accessibilityIdentifier("aboutMe.emergencyWallet")
        case let .pass(pass, _, note, gate):
            HLCard("emergencyCard.title", subtitle: "emergencyCard.appleWallet.lead", layout: .rows) {
                passRows(pass)
                if case .relayOff = gate { gateLines(gate: gate, note: nil) }
                if let note, let key = Self.reasonKey(note) {
                    Text(key).hlText(.note)
                }
                if let notice = store.notice {
                    Text(Self.noticeKey(notice)).hlText(.note)
                        .accessibilityIdentifier("aboutMe.emergencyWallet.notice")
                }
            }
            .accessibilityIdentifier("aboutMe.emergencyWallet")
        }
    }

    /// The relay hint while nobody said no (never once they did: no prompt
    /// unasked), or the reason a disabled action gives.
    @ViewBuilder
    private func gateLines(gate: EmergencyWalletPolicy.ActionGate, note: EmergencyWalletApple.Reason?) -> some View {
        if case let .relayOff(_, dismissed) = gate, !dismissed {
            Text("emergencyCard.appleWallet.relay.hint").hlText(.note)
                .accessibilityIdentifier("aboutMe.emergencyWallet.relayHint")
        }
        if let note, let key = Self.reasonKey(note) {
            Text(key).hlText(.note)
        }
    }

    @ViewBuilder
    private func passRows(_ pass: EmergencyWalletPass) -> some View {
        if let installed = store.installed {
            HLSettingsActionRow(icon: "wallet.pass", title: "emergencyCard.appleWallet.view", presents: .external) {
                // `passURL` opens the pass itself; Wallet is the fallback.
                if let url = installed.passURL ?? URL(string: "shoebox://") { openURL(url) }
            }
            .accessibilityIdentifier("aboutMe.emergencyWallet.view")
            if pass.state == .expired {
                Text("emergencyCard.appleWallet.expired").hlText(.note)
            }
        } else {
            switch pass.state {
            case .live:
                addButton
            case .voided:
                Text("emergencyCard.appleWallet.state.voided").hlText(.note)
            case .expired:
                Text("emergencyCard.appleWallet.expired").hlText(.note)
            case .unknown:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var addButton: some View {
        #if canImport(PassKit) && canImport(UIKit)
            if store.canAddPasses {
                // Apple's own button, never a look-alike (Wallet HIG). Its
                // height follows Apple's minimum; the width is the card's.
                WalletAddPassButton(isEnabled: !store.isWorking && store.gate != .relayNotReady) {
                    Task { await store.addTapped() }
                }
                .frame(maxWidth: .infinity, minHeight: 48, maxHeight: 48)
                .padding(.vertical, HLSpace.sm)
                .accessibilityIdentifier("aboutMe.emergencyWallet.add")
            }
        #endif
    }

    static func reasonKey(_ reason: EmergencyWalletApple.Reason) -> LocalizedStringKey? {
        switch reason {
        case .signerOff: "emergencyCard.appleWallet.unavailable.signer_off"
        case .relayNotReady: "emergencyCard.appleWallet.unavailable.relay_not_ready"
        case .noHttpsOrigin: "emergencyCard.appleWallet.unavailable.no_https_origin"
        case .apiDisabled: "emergencyCard.appleWallet.unavailable.api_disabled"
        case .notAllowed: "emergencyCard.appleWallet.unavailable.not_allowed"
        case .ok, .unknown: nil
        }
    }

    static func noticeKey(_ notice: EmergencyWalletStore.Notice) -> LocalizedStringKey {
        switch notice {
        case .downloadFailed: "emergencyCard.page.downloadError"
        case .signerUnavailable: "emergencyCard.appleWallet.signerBusy"
        }
    }
}

/// Reads the Wallet card's state from the page, which is always there: the
/// card draws nothing until the answer is in, and SwiftUI starts no read on
/// an empty view. Asks again when the server's capability keys arrive after
/// the page did (the first foreground reads both at once) and when another
/// record comes on screen.
struct EmergencyWalletLoad: ViewModifier {
    @Environment(\.appContainer) private var container

    private struct Key: Equatable {
        let featureKeys: String?
        let recordID: String?
    }

    func body(content: Content) -> some View {
        content.task(id: Key(featureKeys: ServerFeatureKeys.observed.value, recordID: container?.activeRecordID)) {
            await container?.emergencyWalletStore.refresh()
        }
    }
}

#if canImport(PassKit) && canImport(UIKit)
    /// `PKAddPassButton`, Apple's "Add to Apple Wallet" artwork, localized by
    /// the system.
    struct WalletAddPassButton: UIViewRepresentable {
        let isEnabled: Bool
        let action: () -> Void

        func makeUIView(context: Context) -> PKAddPassButton {
            let button = PKAddPassButton(addPassButtonStyle: .black)
            button.addTarget(context.coordinator, action: #selector(Coordinator.tapped), for: .touchUpInside)
            return button
        }

        func updateUIView(_ button: PKAddPassButton, context: Context) {
            button.isEnabled = isEnabled
            context.coordinator.action = action
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(action: action)
        }

        @MainActor
        final class Coordinator: NSObject {
            var action: () -> Void

            init(action: @escaping () -> Void) {
                self.action = action
            }

            @objc func tapped() {
                action()
            }
        }
    }

    /// PassKit's add sheet. It shows the pass and lets the person add or
    /// cancel; `onFinish` runs either way.
    struct WalletAddPassesController: UIViewControllerRepresentable {
        let pass: PKPass
        let onFinish: () -> Void

        func makeUIViewController(context: Context) -> UIViewController {
            guard let controller = PKAddPassesViewController(pass: pass) else { return UIViewController() }
            controller.delegate = context.coordinator
            return controller
        }

        func updateUIViewController(_: UIViewController, context: Context) {
            context.coordinator.onFinish = onFinish
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onFinish: onFinish)
        }

        @MainActor
        final class Coordinator: NSObject, PKAddPassesViewControllerDelegate {
            var onFinish: () -> Void

            init(onFinish: @escaping () -> Void) {
                self.onFinish = onFinish
            }

            nonisolated func addPassesViewControllerDidFinish(_: PKAddPassesViewController) {
                MainActor.assumeIsolated { onFinish() }
            }
        }
    }
#endif
