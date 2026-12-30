import Foundation

// MARK: - Third-party integration stores phase

extension AppContainer {
    /// Bundle of the Settings-surface third-party integration stores
    /// (passkey-management, the server's data sources, WHOOP, self-hosted
    /// avatar). Each wraps its already-built repo so the screens go
    /// through Store→Repo, not in-View API. The `public let` handles stay on
    /// `AppContainer` (this just feeds them) so call-sites are unchanged.
    struct IntegrationStoresBundle {
        let passkeyManagement: PasskeyManagementStore
        /// Active sessions. Grouped with the passkey store because
        /// both back the same account-security surface.
        let sessions: SessionsStore
        /// Forced second-factor enrolment gate.
        let mfaEnrollmentGate: MfaEnrollmentGateStore
        let connections: ConnectionStores
        let whoop: WhoopIntegrationStore
        let avatar: AvatarStore
    }

    /// Factory — constructs the integration stores VERBATIM from the prior
    /// inline `init` block (same args, same order, same captures), so the move
    /// is behaviour-identical. `@MainActor` because the stores are
    /// `@MainActor @Observable`.
    ///
    /// `baseURLProvider` is asked when a page is opened, never before: the
    /// address of the moment the container was built is none on a fresh
    /// install and the previous server's after a change. The avatar store's
    /// `refreshProfile` weakly captures the passed-in `settingsStore` so an
    /// upload / delete re-loads the profile (flipped `?v=` cache-buster).
    @MainActor
    static func makeIntegrationStores(
        passkeyRepo: PasskeyRepository,
        sessionsRepo: SessionsRepository,
        accountSecurityRepo: AccountSecurityRepository,
        mfaEnrollmentRepo: MfaEnrollmentRepository,
        mfaEnrollmentHold: MfaEnrollmentHoldControl = .none,
        api: APIClientProtocol,
        whoopRepo: WhoopRepository,
        baseURLProvider: @escaping @MainActor () -> URL?,
        authenticatedSessionRegistry: AuthenticatedSessionLeaseRegistry,
        userIDProvider: @escaping @MainActor () -> String?,
        avatarRepo: AvatarRepository,
        settingsStore: SettingsStore
    ) -> IntegrationStoresBundle {
        let settingsStoreReference = settingsStore
        // The sign-in window of a connection: the session WHOOP uses, over the
        // app and with the browser's cookies. It ends when the person closes
        // it; what came of it is read from the connection's state.
        let signInWindow = WhoopConnectService()
        return IntegrationStoresBundle(
            passkeyManagement: PasskeyManagementStore(repo: passkeyRepo),
            // v1.38.11 — the sessions screen picks its "sign out everywhere"
            // copy by server version, so the store needs a version read. It
            // borrows `AccountSecurityRepository.serverVersion()` (the same
            // `/api/version` probe the 2FA gate uses) rather than growing a
            // second one on `SessionsRepository`.
            sessions: SessionsStore(
                repo: sessionsRepo,
                serverVersion: { try await accountSecurityRepo.serverVersion() }
            ),
            mfaEnrollmentGate: MfaEnrollmentGateStore(repo: mfaEnrollmentRepo, hold: mfaEnrollmentHold),
            connections: ConnectionStores(api: api, openSignIn: { page in
                _ = await signInWindow.connect(connectURL: page)
            }),
            // WHOOP connect runs in an in-app `ASWebAuthenticationSession` (B5
            // cookie round-trip — open `/api/whoop/connect` itself as the start URL).
            whoop: WhoopIntegrationStore(
                repo: whoopRepo,
                connector: WhoopConnectService(),
                baseURLProvider: baseURLProvider,
                authenticatedSessionRegistry: authenticatedSessionRegistry,
                userIDProvider: userIDProvider
            ),
            // Avatar store. `refreshProfile` re-loads the user
            // profile after an upload / delete so the new `avatarUrl` (with the
            // flipped `?v=` cache-buster) propagates to the display surfaces.
            avatar: AvatarStore(
                repo: avatarRepo,
                refreshProfile: { [weak settingsStoreReference] in
                    await settingsStoreReference?.load()
                }
            )
        )
    }
}

extension AppContainer {
    /// Server 1.50 — `APIClient` → ``MfaEnrollmentGateStore``: the first
    /// `403 auth.mfa.enrollment_required` of a session raises the gate on the
    /// same tick, wherever it came from (refresh, a sync pass, a screen).
    /// Detached because the client is an actor and the store `@MainActor`;
    /// idempotent on the client side (`setMfaEnrollmentHandler` overwrites).
    static func wireMfaEnrollmentHold(apiClient: APIClient, gate: MfaEnrollmentGateStore) {
        Task.detached { [gate] in
            await apiClient.setMfaEnrollmentHandler { @Sendable [weak gate] in
                await gate?.syncWithHold()
            }
        }
    }
}
