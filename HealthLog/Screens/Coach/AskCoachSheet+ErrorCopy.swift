import SwiftUI

/// **AskCoach error-banner copy.**
///
/// Maps the view-layer ``LocalLLMError`` (and the typed causes it wraps) to
/// honest, per-case banner strings. Split out of
/// `AskCoachSheet+ServerFallback.swift` (C3 / b199) to keep that file under the
/// 600-line SwiftLint ceiling once the server-arm copy landed.
///
/// **C3 (b199 walkthrough) — the server arm now gets per-case copy too.**
/// Previously `runServerTurn` collapsed every failure into `.modelResponseFailed`
/// → the flat "Response failed. Please try again.", discarding the discriminating
/// cause (no provider/tokens, rate-limited, Coach turned off, offline, missing
/// consent receipt). The store now preserves the typed cause as `.serverFailed`
/// and ``serverErrorCopy(_:)`` maps it — mirroring the BYO arm's
/// ``byoErrorCopy(_:)``. Curated strings only: the raw server `code` is never
/// rendered.
extension AskCoachSheet {
    /// Maps a `LocalLLMError` to user-facing banner copy.
    func errorCopy(_ error: LocalLLMError) -> String {
        switch error {
        case .foundationModelsUnavailable:
            String(localized: "The Coach is currently unavailable.")
        case .modelResponseFailed:
            String(localized: "Response failed. Please try again.")
        case let .byoFailed(byoError):
            byoErrorCopy(byoError)
        case let .serverFailed(serverError):
            serverErrorCopy(serverError)
        case .onDeviceGuardrail:
            // WO-171 — normally shown as ``CoachGuardrailNotice`` in the
            // transcript; this is the same sentence for any other surface.
            String(
                format: String(localized: "coach.crisis.guardrail.body"),
                CrisisGateNotice.make(kind: .emergency).emergencyNumber
            )
        }
    }

    /// **C3 (b199 walkthrough)** — honest, per-case copy for a SERVER-arm Coach
    /// failure, the sibling of ``byoErrorCopy(_:)``. Branches on the typed cause
    /// and maps it to an actionable message — never rendering the raw server
    /// `code` (same discipline as ``byoErrorCopy(_:)``).
    func serverErrorCopy(_ error: Error) -> String {
        switch error {
        case let serverError as CoachServerError:
            switch serverError {
            case let .provider(code):
                Self.providerErrorCopy(code)
            case .decode, .emptyReply:
                String(localized: "Response failed. Please try again.")
            }
        case let hlError as HLError:
            hlErrorCopy(hlError)
        default:
            String(localized: "Response failed. Please try again.")
        }
    }

    /// Maps a server `coach.provider.*` / `coach.budget.*` error code to curated
    /// user copy. Never renders the raw code; an unknown code falls through to the
    /// generic retry.
    static func providerErrorCopy(_ code: String) -> String {
        switch code {
        case "coach.provider.none":
            String(
                localized: "No AI provider is available. Set one up in Settings → Assistant."
            )
        case "coach.provider.rate_limited":
            String(localized: "The Coach is busy right now. Try again shortly.")
        case "coach.budget.exceeded":
            // The user hit their daily AI budget. Honest + actionable
            // (the budget resets) rather than the flat "Response failed".
            String(localized: "You've used today's AI budget. It resets tomorrow.")
        case "coach.provider.credential_expired":
            // The server provider's credential expired (e.g. an OAuth
            // token lapsed). Point at where the user can fix it.
            String(localized: "Your AI provider needs reconnecting. Check Settings → Assistant.")
        case "coach.provider.reasoning_only":
            // KONTO (#151, server 1.46.0) — every provider in the chain
            // answered with reasoning and no reply, even after a second ask.
            // Retrying may help; another model usually does.
            String(localized: "coach.error.reasoningOnly")
        case "coach.provider.timeout":
            // #184 (server 1.48.3) — a pinned provider took too long.
            String(localized: "coach.error.providerTimeout")
        case "coach.provider.unreachable":
            // #184 — a pinned provider could not be reached at all.
            String(localized: "coach.error.providerUnreachable")
        case CoachConversationStore.messageTooLongCode:
            // N13 — over the server's 4000 characters.
            String(localized: "coach.error.messageTooLong \(CoachConversationStore.serverMessageLimit)")
        case CoachConversationStore.conversationGoneCode:
            // N13 — the running conversation was deleted.
            String(localized: "coach.error.conversationGone")
        default:
            String(localized: "The Coach couldn't answer right now. Try again shortly.")
        }
    }

    /// Maps transport / gating ``HLError`` cases surfaced by the server arm to
    /// honest copy (Coach turned off, offline, consent-required).
    private func hlErrorCopy(_ error: HLError) -> String {
        switch error {
        case let .aiUnavailable(refusal):
            // One sentence per reason. Before, every refusal read
            // "turned off for your account" and an operator-disabled Coach
            // (whose refusal was never recognised) asked for consent.
            Self.coachRefusalCopy(refusal)
        case .moduleDisabled:
            // `module.disabled` beside an AI refusal: the capability mirror
            // (``AICapabilityGate``) carries the server's reason.
            Self.coachRefusalCopy(
                AIRefusal.implied(
                    by: appContainer?.aiCapabilityGate.state(.coach)
                        ?? AICapabilityState(available: false, reason: .moduleDisabled, onDeviceAllowed: false),
                    for: .coach
                )
            )
        case .rateLimited:
            // A TRANSPORT 429 (per-user 20/min limit) surfaced as
            // `HLError.rateLimited`, distinct from the provider `error` frame
            // `coach.provider.rate_limited`. Honest "busy" copy with a retry hint.
            String(localized: "The Coach is busy right now. Try again in a moment.")
        case .offline,
             .network(.connectionLost),
             .network(.dnsFailure),
             .network(.timeout):
            String(
                localized: "You're offline — the server Coach needs a connection."
            )
        case let .server(status, code, _) where status == 403 && (code == nil || code == AIRefusal.consentRequiredCode):
            // `consent.ai.required` (server v1.39 sends it in `meta.errorCode`),
            // or a pre-v1.39 403 without a code: the missing consent receipt.
            String(
                localized: "The Coach needs your consent to use external AI. Grant it in Settings → Assistant."
            )
        default:
            String(localized: "Response failed. Please try again.")
        }
    }

    /// Honest, per-case copy for a BYO-key Coach failure. Maps the
    /// typed ``BYOLLMError`` to an actionable message (invalid key → point at
    /// Settings; unreachable / rate-limited / provider-down → plain retry copy).
    func byoErrorCopy(_ error: BYOLLMError) -> String {
        switch error {
        case .invalidKey, .invalidConfiguration:
            String(localized: "Your key was rejected. Check it in Settings → Assistant.")
        case .rateLimited:
            String(localized: "Your provider is rate-limiting requests. Try again shortly.")
        case .quotaExhausted:
            String(localized: "Your provider quota is used up. Check your account.")
        case .modelNotFound:
            String(localized: "That model is unknown to your provider. Pick another in Settings.")
        case .unreachable:
            String(localized: "Couldn't reach your provider. Check your connection.")
        case .providerUnavailable:
            String(localized: "Your provider is temporarily unavailable. Try again later.")
        case .safetyRefused:
            String(localized: "Your provider declined to answer this request.")
        case .badRequest, .decode:
            String(localized: "Response failed. Please try again.")
        }
    }

    /// **One plain sentence per reason the `coach`
    /// capability is unavailable.** The reason (from `meta.reason` or the
    /// capability gate) wins; the code family is the fallback. Never renders
    /// the raw code.
    static func coachRefusalCopy(_ refusal: AIRefusal) -> String {
        switch refusal.impliedState.reason ?? .unknown {
        case .operatorDisabled:
            String(localized: "The Coach is turned off on your server.")
        case .notPermittedForRecord:
            String(localized: "The Coach isn't available for this person's data.")
        case .moduleDisabled:
            String(localized: "The Coach is off because a module it needs is turned off.")
        case .userDisabled:
            String(localized: "You've turned the Coach off. You can turn it back on in Settings.")
        case .noProvider:
            String(localized: "No AI provider is available. Set one up in Settings → Assistant.")
        case .consentRequired:
            String(localized: "The Coach needs your consent to use external AI. Grant it in Settings → Assistant.")
        case .usageLevel:
            String(localized: "ai.reason.usageLevel")
        case .checkFailed, .unknown:
            String(localized: "The Coach isn't available right now. Try again later.")
        }
    }

    /// The refusal that closes the whole sheet, or `nil` while any arm may
    /// still serve the Coach (``AICapabilityState/offersEntryPoint``). A
    /// missing provider or consent is not a closure: the sheet's own
    /// provider / consent flows handle those.
    @MainActor
    static func coachEntryRefusal(_ gate: AICapabilityGate) -> AIRefusal? {
        let state = gate.state(.coach)
        return state.offersEntryPoint ? nil : AIRefusal.implied(by: state, for: .coach)
    }
}
