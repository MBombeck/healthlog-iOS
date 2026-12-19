import Foundation

/// v0.11 marathon — the server-arm decision gate, split out of
/// `CoachConversationStore.swift` to keep that file under the 600-line SwiftLint
/// ceiling. These computed properties decide whether a Coach send routes to the
/// server arm, asks for consent, or stays on-device.
///
/// **AI-1 fix:** the gate now consults the user's *explicit* "External AI"
/// (`.online`) pick via ``CoachConversationStore/prefersServerArm`` — when set,
/// the server arm wins even on an AI-capable device, mirroring the BYO-key arm's
/// precedence, instead of being silently overridden by on-device. Consent stays
/// fail-closed throughout: an un-granted `serverConsentGate` returns `false`
/// regardless of the explicit pick, so no health data leaves the device without
/// the per-provider consent (Apple 5.1.2(i)).
public extension CoachConversationStore {
    /// **WO-171** — `true` only when the on-device model may answer a Coach
    /// question: it is ready AND ``OnDeviceHealthText`` allows free-form health
    /// text. While the switch is off the on-device arm never runs, so a
    /// consented server or own key is the only way to an answer.
    var onDeviceArmAvailable: Bool {
        OnDeviceHealthText.isEnabled && service.isReady
    }

    /// `true` when a server service is wired AND the user explicitly picked the
    /// server arm. The "honour the pick" signal: the server arm is preferred even
    /// on an AI-capable device (mirroring BYO).
    internal var explicitlyPrefersServer: Bool {
        serverService != nil && (prefersServerArm?() ?? false)
    }

    /// `true` when the server arm is applicable
    /// BUT the consent gate is not yet granted; the sheet surfaces a consent CTA
    /// instead of a dead kill-card. **v0.11:** also `true` for an explicit
    /// server pick on a capable device that hasn't consented yet — so the pick
    /// lands on the CTA rather than being silently re-routed to on-device.
    var serverFallbackNeedsConsent: Bool {
        guard serverService != nil else { return false }
        // Applicable when on-device can't serve OR the user explicitly chose the
        // server arm; either way an un-granted gate means "needs consent".
        guard !onDeviceArmAvailable || explicitlyPrefersServer else { return false }
        return serverConsentGate?() == false
    }

    /// `true` when sends should route through the server arm: a server service
    /// is wired, consent is granted, AND either the on-device model is not ready
    /// (legacy fallback) OR the user explicitly picked the server arm — in which
    /// case it wins even on an AI-capable device. Fail-closed: an
    /// un-granted `serverConsentGate` returns `false` regardless of the pick, so
    /// nothing is transmitted off-device without the per-provider consent.
    var shouldUseServerFallback: Bool {
        guard serverService != nil else { return false }
        guard !onDeviceArmAvailable || explicitlyPrefersServer else { return false }
        return serverConsentGate?() ?? true
    }

    /// **C1 (b199 walkthrough) — seed the active-arm provenance pill BEFORE the
    /// first turn.** `usingServerFallback` / `usingBYO` were only latched inside
    /// the turn runners (`runServerTurn` / `runBYOTurn`), so the first paint of a
    /// server/BYO conversation showed the *on-device* pill until the user's first
    /// send flipped it — the jarring "it switched on me" the operator flagged.
    /// The view calls this when it routes to the conversation surface so the
    /// honest egress pill shows from first paint. Cheap; never flips a turn that
    /// is already in flight.
    func seedIntendedArm() {
        guard !isResponding else { return }
        if shouldUseBYO {
            setIntendedArm(server: false, byo: true)
        } else if shouldUseServerFallback {
            setIntendedArm(server: true, byo: false)
        } else {
            setIntendedArm(server: false, byo: false)
        }
    }

    /// **WO-171 — whether the empty Coach may promise the private path.**
    /// `true` only when the on-device arm really answers the next turn: the
    /// switch allows on-device health text, the model is ready and neither the
    /// server nor an own key is the seeded arm. With `OnDeviceHealthText`
    /// off (1.7.1) it is always `false`, so the "never leaves the device" line
    /// can never stand over an External AI or own-key conversation.
    var showsOnDevicePrivacyNote: Bool {
        OnDeviceHealthText.isEnabled && onDeviceArmAvailable && !usingServerFallback && !usingBYO
    }

    /// **The `coach` capability, per arm.** The server
    /// resolves it (`/api/auth/me` `ai.capabilities.coach`); the store only
    /// picks the half that applies to the arm the next turn would take:
    ///
    /// - server arm → `available` (the server would refuse otherwise);
    /// - on-device arm and own-key arm → `onDeviceAllowed` (the operator's and
    ///   the person's decisions hold on the device too; a missing server
    ///   provider or server consent do not concern it).
    ///
    /// Returns the refusal to surface instead of running the turn, or `nil`
    /// when the turn may run (or no capability reader is wired — unit tests,
    /// and a server older than v1.39 reads the legacy "allowed" state).
    func coachCapabilityRefusal() -> AIRefusal? {
        guard let aiCapabilities else { return nil }
        let state = aiCapabilities.state(.coach)
        let allowed = if shouldUseBYO {
            state.allowsOnDevice
        } else if shouldUseServerFallback {
            state.isAvailable
        } else {
            state.allowsOnDevice
        }
        return allowed ? nil : AIRefusal.implied(by: state, for: .coach)
    }
}
