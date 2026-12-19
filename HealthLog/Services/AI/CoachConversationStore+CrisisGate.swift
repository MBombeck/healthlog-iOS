import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

#if canImport(SpeziChat)
    import SpeziChat
#endif

/// **WO-171** — the crisis gate and the on-device guardrail notice on the
/// Coach store.
///
/// The gate runs first in every turn (`runHeldTurn`), before the capability
/// check and before any arm is picked, so the on-device model, the own-key
/// provider and the server all stay out of a crisis turn. The person's text is
/// already in the transcript; the card stands under it in place of an answer.
public extension CoachConversationStore {
    /// Run ``CrisisGate`` on the person's message. On a hit, set the card and
    /// return `true`: the caller runs no model. On a miss, clear any card a
    /// previous turn left and return `false`.
    internal func applyCrisisGate(to userText: String) -> Bool {
        guard let match = CrisisGate.evaluate(userText) else {
            crisisNotice = nil
            return false
        }
        // Only the static kind and rule label are logged, never the text.
        // swiftlint:disable:next hllog_public_privacy_interpolation
        HLLog.api.notice(
            "Coach crisis gate fired (\(match.kind.rawValue, privacy: .public), rule \(match.rule, privacy: .public))"
        )
        lastError = nil
        crisisNotice = CrisisGateNotice.make(kind: match.kind)
        return true
    }

    /// `true` when Apple's guardrail stopped the latest on-device turn.
    var isShowingGuardrailNotice: Bool {
        lastError?.isOnDeviceGuardrail == true
    }

    /// `true` when the guardrail notice may offer the external provider: a
    /// server Coach is wired, its consent is granted and the operator allows
    /// it. Never `true` without consent, so the offer cannot move health data
    /// off the device behind the person's back.
    var canOfferExternalArm: Bool {
        guard serverService != nil, serverConsentGate?() == true else { return false }
        return aiCapabilities?.state(.coach).isAvailable ?? true
    }

    /// Ask the external provider the question the on-device guardrail
    /// stopped, once. The person's AI choice stays as it is; the next question
    /// goes to the on-device model again.
    func retryLastTurnExternally() async {
        guard canOfferExternalArm, let userText = lastUserText() else { return }
        lastError = nil
        // The gate already let this text through, but the check is cheap and
        // keeps the rule "no model on a crisis turn" local to every entry.
        if applyCrisisGate(to: userText) { return }
        if refusesOverlongServerMessage(userText) { return }
        await runServerTurn(userText: userText)
    }

    /// The text of the latest user turn in the transcript.
    internal func lastUserText() -> String? {
        #if canImport(SpeziChat)
            chat.last(where: { $0.role == .user })?.content
        #else
            chat.last
        #endif
    }

    /// Does this error mean Apple's guardrail (or the model's refusal)
    /// stopped the turn?
    nonisolated static func isOnDeviceGuardrailBlock(_ error: Error) -> Bool {
        #if canImport(FoundationModels)
            if let generationError = error as? LanguageModelSession.GenerationError {
                switch generationError {
                case .guardrailViolation, .refusal: return true
                default: return false
                }
            }
            if #available(iOS 27.0, macOS 27.0, *), let modelError = error as? LanguageModelError {
                switch modelError {
                case .guardrailViolation, .refusal: return true
                default: return false
                }
            }
        #endif
        return false
    }
}

public extension LocalLLMError {
    /// `true` for ``LocalLLMError/onDeviceGuardrail``.
    var isOnDeviceGuardrail: Bool {
        if case .onDeviceGuardrail = self { return true }
        return false
    }
}
