import Foundation

// **A new iPhone set up from the old one (server finding 27.11.).**
//
// A backup or Quick Start carries the app's `UserDefaults` to the new device,
// and with them "relay on" and "Live Activity updates on". It carries no
// Keychain item of this app: every one is `AfterFirstUnlockThisDeviceOnly`.
// So the new device has a new device id, no sign-in and no relay key, the
// server holds neither consent nor binding for it, and the app still showed
// the relay as on and sent `relayConsent.granted: true` with every
// registration, although nobody had tapped "Turn on" there.
//
// What tells the two apart is the binding key: it is made by the first
// binding statement, it stays when the relay goes off, and it never leaves
// the device. "On" without it was not answered here.
//
// #223: the "on" is still the person's own choice for this account, so
// the new device binds with a key of its own and the relay keeps working
// without asking again (``resumeRestoredConsent(_:)``). Only when the consent
// text changed since does the local state go back to "never asked", a
// consent the server may already hold for this device is withdrawn, and the
// question comes again with one sentence that says why.

extension PushRelayStore {
    /// Whether this installation ever signed a binding. `nil` while the
    /// Keychain cannot say (before first unlock, or an item this build
    /// cannot read): then nothing is decided.
    var holdsBindingKey: Bool? {
        switch keyring.read() {
        case let .found(state): state.bindingKey != nil || state.binding != nil
        case .missing: false
        case .unavailable, .unreadable: nil
        }
    }

    /// "Turn on" was tapped here (the binding key exists) and no statement
    /// was ever signed (no binding record): the app ended before the first
    /// APNs token. The binding is still due after a relaunch. Without the key
    /// the "on" is not this device's (``settleConsentOfAnotherDevice(_:)``).
    var bindingOwedSinceTurnOn: Bool {
        guard isOn, !bindingDue, signedBinding == nil, case let .found(state) = keyring.read() else { return false }
        return state.bindingKey != nil && state.binding == nil
    }

    /// The question was answered on this device, either way.
    func answeredOnThisDevice() {
        notOnThisDevice = false
        defaults.removeObject(forKey: key("notOnThisDevice"))
    }

    /// "On" is another device's answer: this one is back at "never asked",
    /// with nothing left of the other one's binding attempts.
    func forgetConsentOfAnotherDevice() {
        for suffix in ["on", "answered", "consentVersion", "rebindAttempts", "lastBindingAt", "bindPausedUntil"] {
            defaults.removeObject(forKey: key(suffix))
        }
        defaults.set(true, forKey: key("notOnThisDevice"))
        markNeverAnswered()
        acceptedConsentVersion = nil
        needsReconnect = false
        notOnThisDevice = true
        clearLiveActivityLocally()
    }

    /// Run on every `/me` reading, before the relay state is acted on.
    /// Returns whether a registration should go out (a withdrawal).
    ///
    /// Never while a binding of this device is on its way: right after
    /// "Turn on" the key is made by the registration that follows.
    func settleConsentOfAnotherDevice(_ next: RelayCapability) async -> Bool {
        guard !bindingDue, !awaitingBinding, signedBinding == nil, holdsBindingKey == false else { return false }
        // The server holds a binding for this device id: it was signed on
        // this device, so the "on" is this device's answer (iPad, build 334).
        // A backup restored to another device arrives with a new id, and the
        // server knows no binding for it.
        if isOn, let state = next.device?.relayState, state != .none { return false }
        let serverHolds = next.device.map { $0.consent || $0.relayState != .none } ?? false
        if isOn {
            // #223: the person's "on" came with the backup. Under the text
            // they accepted it binds again with this device's own key, without
            // asking; only a changed text asks.
            if resumeRestoredConsent(next) { return true }
            forgetConsentOfAnotherDevice()
            // The stored push-to-start token may be the other device's.
            pushToStartToken = currentPushToStartToken?()
            await onLiveActivityConsentWithdrawn?()
        } else if !serverHolds || consentWithdrawalDue || strayConsentWithdrawn {
            return false
        }
        // What an earlier build sent without a tap, or what a row kept over
        // a reinstall: taken back, so server and device agree on "off".
        strayConsentWithdrawn = serverHolds
        consentWithdrawalDue = serverHolds
        return serverHolds
    }
}
