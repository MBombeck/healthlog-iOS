import Foundation

/// The Wallet card's rules as pure functions (#193). The server resolves
/// availability; these only say how the app renders the answer and when it
/// keeps an installed pass current.
public enum EmergencyWalletPolicy {
    /// Whether the card's action (add, or create on the web) can run, per
    /// `state` (features key `profile.emergency-card-apple-wallet-state`).
    public enum ActionGate: Equatable, Sendable {
        /// Run it, as before the relay gate.
        case open
        /// The relay that would sign is off: the action stays and a tap
        /// explains, by `relayAction`. `hintDismissed`: no prompt unasked.
        case relayOff(EmergencyWalletApple.RelayAction, hintDismissed: Bool)
        /// The relay is on but does not sign yet: the action shows disabled.
        case relayNotReady
    }

    /// What the card shows.
    public enum Presentation: Equatable, Sendable {
        /// Nothing: no features key, no block, or a record the caller may
        /// not make a pass for and no pass.
        case hidden
        /// No pass yet: "Create on the web", behind its gate. `note` is the
        /// server's reason when the action is disabled.
        case createOnWeb(URL, gate: ActionGate = .open, note: EmergencyWalletApple.Reason? = nil)
        /// The record has a pass. `note` is the server's reason when it
        /// cannot make passes right now.
        case pass(
            EmergencyWalletPass,
            passTypeIdentifier: String,
            note: EmergencyWalletApple.Reason?,
            gate: ActionGate = .open
        )
    }

    /// Contract: nothing when `available == false && pass == null`; the
    /// reason text otherwise. `featureOpen` is the
    /// `profile.emergency-card-apple-wallet` key of `/api/version`;
    /// `stateOpen` its `-state` companion, under which the card renders from
    /// `state` and never recomputes it from `reason`.
    public static func presentation(
        apple: EmergencyWalletApple?,
        featureOpen: Bool,
        stateOpen: Bool = false,
        origin: URL?
    ) -> Presentation {
        guard featureOpen, let apple else { return .hidden }
        if stateOpen, let state = apple.state {
            return gatedPresentation(apple: apple, state: state, origin: origin)
        }
        if let pass = apple.pass {
            // Without a Pass Type ID PassKit cannot find the pass, so the
            // card cannot tell installed from not.
            guard let typeIdentifier = apple.passTypeIdentifier else { return .hidden }
            return .pass(pass, passTypeIdentifier: typeIdentifier, note: reasonNote(apple))
        }
        guard apple.available, let url = createURL(origin: origin, path: apple.createPath) else { return .hidden }
        return .createOnWeb(url)
    }

    /// The server's reason worth a line: not `ok`, not unknown, and only
    /// while it cannot make passes.
    private static func reasonNote(_ apple: EmergencyWalletApple) -> EmergencyWalletApple.Reason? {
        apple.available || apple.reason == .unknown || apple.reason == .ok ? nil : apple.reason
    }

    /// The relay gate: `available` as before, `relay_off` keeps the action
    /// behind the dialog, `relay_not_ready` disables it with the reason;
    /// `not_configured` and every other or unknown state is unavailable.
    private static func gatedPresentation(
        apple: EmergencyWalletApple,
        state: EmergencyWalletApple.State,
        origin: URL?
    ) -> Presentation {
        let gate: ActionGate? = switch state {
        case .available: .open
        case .relayOff: .relayOff(apple.relayAction ?? .unknown, hintDismissed: apple.relayHintDismissed)
        case .relayNotReady: .relayNotReady
        case .notConfigured, .noHttpsOrigin, .apiDisabled, .notAllowed, .unknown: nil
        }
        let disabledNote: EmergencyWalletApple.Reason? = gate == .relayNotReady
            ? (reasonNote(apple) ?? .relayNotReady)
            : nil
        if let pass = apple.pass {
            guard let typeIdentifier = apple.passTypeIdentifier else { return .hidden }
            return .pass(
                pass,
                passTypeIdentifier: typeIdentifier,
                note: gate == nil ? reasonNote(apple) : disabledNote,
                gate: gate ?? .open
            )
        }
        guard let gate, let url = createURL(origin: origin, path: apple.createPath) else { return .hidden }
        return .createOnWeb(url, gate: gate, note: disabledNote)
    }

    /// `createPath` on the instance origin, https only (the server answers
    /// `no_https_origin` otherwise anyway).
    static func createURL(origin: URL?, path: String) -> URL? {
        guard let origin, origin.scheme?.lowercased() == "https", origin.host() != nil else { return nil }
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        let parts = path.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let base = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = base + String(parts.first ?? "")
        components.query = nil
        components.fragment = parts.count > 1 ? String(parts[1]) : nil
        return components.url
    }

    /// What to do for an installed pass on foreground or after a sync.
    public struct Sync: Equatable, Sendable {
        /// Download the current version and `replacePass(with:)`.
        public var replace: Bool
        /// Ask once whether to remove the withdrawn pass from Wallet.
        public var askRemoval: Bool

        public static let nothing = Sync(replace: false, askRemoval: false)
    }

    /// Replace when the server's `contentChangedAt` is newer than what the app
    /// stored at its last add or replace (or when it stored nothing: a pass
    /// added on the web). A withdrawn pass is replaced by its withdrawn
    /// version, then the person is asked once. Expired: Wallet greys it out
    /// itself. A pass not in Wallet is never touched: adding takes a tap.
    public static func sync(
        pass: EmergencyWalletPass,
        installed: Bool,
        storedChangedAt: Date?,
        askedRemoval: Bool
    ) -> Sync {
        guard installed, let changed = pass.contentChangedAt else { return .nothing }
        let newer = storedChangedAt.map { changed > $0 } ?? true
        switch pass.state {
        case .live:
            return Sync(replace: newer, askRemoval: false)
        case .voided:
            return Sync(replace: newer, askRemoval: !askedRemoval)
        case .expired, .unknown:
            return .nothing
        }
    }
}
