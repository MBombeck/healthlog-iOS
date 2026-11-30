import Foundation

/// The pure decision behind the Insights Coach
/// re-engage affordance, extracted from `InsightsScreen.swift` to keep that file
/// under the file_length ceiling (PROJECT_GUIDE.md file_length discipline). Kept as a
/// `static` pure function (like `InsightsScreen+Helpers`) so the call site — which
/// owns the `private` `@Environment` reads — passes the inputs and this stays
/// unit-pinnable out of the View body.
extension InsightsScreen {
    /// True when the Coach is currently SUPPRESSED (`aiMode == .none`) but a server
    /// provider exists and the user simply hasn't consented yet (or declined the
    /// auto-sheet once, which permanently silences the shell auto-gate at
    /// `AuthenticatedShell.swift:250`). Without an affordance the Insights coach
    /// surface is a dead end: a prior decline / intent-only state hides the Coach
    /// with NO path back. When true the screen renders a calm "Enable the coach"
    /// entry (header circle + body card) that re-opens the consent choice via
    /// `AIConsentStore.requestExplicitPrompt()` — the shell's explicit-CTA path
    /// BYPASSES the `wasDeclined` suppression, so a declined user can re-engage and
    /// a grant can land.
    ///
    /// **Admin/server-managed providers are now in scope.**
    /// Server v1.16.16 reports `aiAvailable == true` && `managedBy == "server"`
    /// even when `GET /api/user/ai-provider` exposes no per-user provider. In that
    /// case the re-engage CTA targets the **server-managed consent scope** (not a
    /// concrete provider), so the affordance is offered and the grant lands. Pass
    /// `isServerManagedAvailable` + `hasServerManagedConsent` for that path; the
    /// user-configured path (`resolvedProvider != .unconfigured`) is unchanged.
    ///
    /// - Parameters:
    ///   - consent, provider: the server's `ai.consent` and `ai.provider` of
    ///     `/api/auth/me`. With a consent verdict they are the only signal,
    ///     see ``consentRequestWanted(consent:provider:)``.
    ///   - aiMode: the resolved `AIMode` (on a server without a consent
    ///     verdict the affordance is only for `.none`).
    ///   - coachCapability: the server-resolved `coach` capability,
    ///     `nil` on a server older than v1.39. When present it is the only
    ///     signal: re-engage is offered exactly when the server says the Coach
    ///     waits on consent (`reason == consent_required`).
    ///   - resolvedProvider: the server-resolved `AIProvider`.
    ///   - hasConsentForProvider: whether consent is already granted for it.
    ///   - isServerManagedAvailable: `config.usesProviderOpaqueAIConsent`.
    ///   - hasServerManagedConsent: whether the server-managed scope is granted.
    static func isCoachReengageAvailable(
        consent: AIStandingConsent? = nil,
        provider: AIProviderState? = nil,
        aiMode: AIMode,
        coachCapability: AICapabilityState? = nil,
        resolvedProvider: AIProvider,
        hasConsentForProvider: Bool,
        isServerManagedAvailable: Bool = false,
        hasServerManagedConsent: Bool = false,
        isAIExplicitlyUnavailable: Bool = false
    ) -> Bool {
        if let wanted = consentRequestWanted(consent: consent, provider: provider) { return wanted }
        guard aiMode == .none else { return false }
        if let coachCapability {
            return coachCapability.reason == .consentRequired
        }
        guard !isAIExplicitlyUnavailable else { return false }
        // Server/admin-managed external AI: offer the re-engage
        // CTA against the server-managed scope when consent hasn't landed yet.
        if isServerManagedAvailable {
            return !hasServerManagedConsent
        }
        guard resolvedProvider != .unconfigured else { return false }
        return !hasConsentForProvider
    }

    /// **The server's rule for the consent request** (web
    /// `ai-consent-request.tsx`, resolver `resolveAiConsentState`): asked
    /// exactly when `ai.consent.status` is `needed` and `ai.provider`
    /// says this person could set AI up for the record (`canConfigure`: the
    /// own record, AI not switched off by the operator).
    ///
    /// The server alone knows whether asking would open anything. Deriving
    /// it here from the Coach's reason and the local receipt asked a person
    /// with a key of their own, where nothing is needed, and stayed silent
    /// where the Coach is off and the analysis still waits on consent.
    ///
    /// `nil` when the server sent no consent verdict (before 1.43.2, or a
    /// status this build does not know); the caller's older rule then holds.
    static func consentRequestWanted(consent: AIStandingConsent?, provider: AIProviderState?) -> Bool? {
        guard let verdict = consent?.verdict else { return nil }
        return verdict == .needed && provider?.canConfigure == true
    }
}
