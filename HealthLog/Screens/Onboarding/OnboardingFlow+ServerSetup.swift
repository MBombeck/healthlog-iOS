import SwiftUI

/// **Server 1.50 (`setup.resolved-state`): the setup resumes where the server
/// says it stands.** Lives beside `OnboardingFlow` because that file carries
/// the flow's own route; this is the one decision the new contract adds to it
/// and the one surface it opens.
extension OnboardingFlow {
    /// What the account's own completion read says, as the plan asks it:
    /// `nil` when that read did not resolve.
    nonisolated static func accountSetupComplete(for route: PostAuthenticationRoute) -> Bool? {
        switch route {
        case .authenticatedShell: true
        case .setup: false
        case .retryCompletionLookup: nil
        }
    }

    /// Whether the server lists the key: this sign-in's `/api/version`
    /// answer, else the answer the app remembers.
    nonisolated static func setupKeyIsOpen(features: [String]?, remembered: Bool) -> Bool {
        features.map(SetupFeature.isOpen(in:)) ?? remembered
    }

    /// Reads the resolved setup state and, when the flow is owed, opens it on
    /// the screen the server names. `false` means the key is not listed or
    /// the server's flow has nothing for this account, and the route decided
    /// from the account goes on exactly as before.
    func enterServerSetupIfOwed(
        accountRoute: PostAuthenticationRoute,
        owner: PostAuthenticationRouteInput.Owner
    ) async -> Bool {
        guard let container else { return false }
        let transport = SetupRepository(api: container.api)
        let features = await transport.serverFeatures()
        guard Self.setupKeyIsOpen(features: features, remembered: SetupFeature.isOpen()) else { return false }
        let state = try? await transport.state()
        guard !Task.isCancelled, authStore.authenticatedRouteOwner == owner else { return true }
        guard let state else {
            // The server resolves the setup and did not answer: ask again,
            // never guess a route.
            advance(to: .completionUnavailable)
            return true
        }
        let accountComplete = Self.accountSetupComplete(for: accountRoute)
        guard SetupFlowPlan.walksServerFlow(
            person: state.person,
            firstRunOwed: state.firstRunOwed,
            accountSetupComplete: accountComplete
        ) else {
            // No word from the server (no `firstRunOwed`, flow not done):
            // the route decided from the account goes on as before.
            guard state.firstRunOwed == false || state.person.status == .done else { return false }
            // The server owes no first run or calls the setup done: only
            // this device's own half can still be owed.
            await enter(PostAuthenticationRouteResolver.setupScope(
                accountSetupComplete: true,
                deviceLocalSetup: deviceLocalSetupState()
            ))
            return true
        }
        let deviceLocal = await deviceLocalSetupState()
        let model = SetupFlowModel(transport: transport, includesHealthKit: includesHealthKit)
        let hasScreen = await model.begin(state: state, owesDeviceScreens: deviceLocal == .outstanding)
        guard !Task.isCancelled, authStore.authenticatedRouteOwner == owner else { return true }
        guard hasScreen else {
            // The flow stands on a screen this build does not have: hand
            // over; the setup card's "Continue setting up" leads on.
            enter(PostAuthenticationRouteResolver.setupScope(accountSetupComplete: true, deviceLocalSetup: deviceLocal))
            return true
        }
        draft.setupFlow = model
        advance(to: .serverSetup)
        return true
    }

    /// The server's flow, or the lookup again when a rebuilt window lost it.
    @ViewBuilder
    var serverSetupStep: some View {
        if let model = draft.setupFlow {
            SetupFlowView(model: model, onFinished: { finishOnboarding() })
        } else {
            CompletionLookupStep()
                .task { resolvePostAuthenticationRoute() }
        }
    }
}
