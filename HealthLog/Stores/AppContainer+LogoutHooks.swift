import Foundation
import Synchronization

// MARK: - Logout / unauthorized hook wiring

extension AppContainer {
    /// Typed session-boundary surface consumed by Plan 06-05 when it becomes
    /// the sole owner of terminal teardown ordering. Creating the hooks here
    /// does not activate or invalidate a session and therefore preserves all
    /// current runtime paths.
    var authenticatedSessionBoundaryHooks: AuthenticatedSessionBoundaryHooks {
        let registry = authenticatedSessionRegistry
        return AuthenticatedSessionBoundaryHooks(
            invalidate: {
                registry.invalidate()
            },
            // Quiescence is real now: awaits every registered
            // owned-task cancel-and-drain seam of the composition.
            awaitQuiescence: { [weak self] in
                await self?.drainAuthenticatedSessionWork()
            },
            activate: { ownerID in
                registry.activate(ownerID: ownerID)
            }
        )
    }

    /// Wires sharing recovery plus the sign-out seams onto the already-built `authStore` +
    /// `unauthorizedRef`: the 401→`handleUnauthorized` bridge, the
    /// account-deletion cleanup hook and the user-initiated post-logout hook.
    /// All of them route through the shared
    /// `performFullLocalLogout(reason:)` cascade so every logout path wipes the
    /// SAME surface.
    ///
    /// An instance method (not a static factory) because three of the four
    /// hooks weakly capture `self` to reach the cascade — `init` calls this at
    /// the end, after every stored property is assigned, so the `self`-capture
    /// is fully valid. Body moved VERBATIM from the prior inline `init` block.
    func wireLogoutHooks(apiClient: APIClient) {
        // Sign-out and account deletion inside the demonstration end it.
        authStore.onDemoEnd = { [weak self] in
            await self?.endDemo()
        }
        // Sharing grant/session recovery is deliberately narrower than logout:
        // keep credentials, auth phase, local preferences, and the owner-bound
        // outbox, but empty every store/cache that can have painted through an
        // X-HealthLog-Account selector. Install cleanup first so the API handler
        // can never publish the reconciled actor over stale selected-record data.
        authStore.sharingScopeCleanupHook = { [weak self] in
            await self?.performSharingScopeCleanup()
        }
        let sharingStore = authStore
        apiClient.setSharingRecoveryHandler { [weak sharingStore] event in
            await sharingStore?.handleSharingRecovery(event)
        }

        // 401 → AuthStore.handleUnauthorized() bridge.
        //
        // The cascade body now lives in
        // `AppContainer.performFullLocalLogout(reason: .tokenExpired)` so
        // all four logout paths (user-tap / 401 / account-delete / switch-
        // server) wipe the SAME surface. The bridge only retains the
        // `AuthStore.handleUnauthorized()` call because it has to transition
        // the auth phase + wipe the auth-bundle keychain entries, which
        // live in HealthLogCore and don't have AppContainer visibility.
        let storeForBridge = authStore
        unauthorizedRef.set { [weak self, weak storeForBridge] in
            // Eligibility probe FIRST, without publishing anything.
            // Only an active session (`.authenticated` / `.authenticating`)
            // with no deletion reconciliation owning the account boundary is
            // torn down. A web-deletion reconciliation's stronger
            // `.accountDeleted` cascade owns cleanup; starting `.tokenExpired`
            // here would expose the login UI and let a replacement session
            // race the still-running deletion wipe. Deliberately NO account-
            // boundary acquisition here: the bridge can fire re-entrantly
            // from network calls made WHILE `login()`/`logout()` hold the
            // boundary, and queueing would deadlock the very call that
            // surfaced the 401.
            guard await storeForBridge?.shouldBeginUnauthorizedTeardown() ?? false else { return }
            // In a task of its own: the 401 may have come up inside a load the
            // cascade cancels (``OutlivingLoads``, a shared read), and the
            // wipes below must not run in a cancelled task.
            await Task {
                // Shared cascade FIRST (invalidate lease → cancel/drain owned
                // tasks → reason-specific clears). Captures `self` weakly — if the
                // container is torn down between the 401 and the cleanup hop, the
                // wipe simply no-ops.
                await self?.performFullLocalLogout(reason: .tokenExpired)
                // Phase + atomic auth-bundle keychain wipe + AWAITED HK-anchor
                // cleanup, then the terminal publication — deliberately LAST, so
                // no login surface exists (and no replacement admission can
                // begin) until every cleanup stage above has completed. This
                // stays outside `performFullLocalLogout` because phase
                // transitions are AuthStore's concern.
                _ = await storeForBridge?.handleUnauthorized()
            }.value
        }

        // Account-Deletion-Cleanup-Hook: wird vom `AuthStore.deleteAccount`
        // NACH dem erfolgreichen Server-DELETE + Keychain-Wipe aufgerufen,
        // aber VOR dem Phase-Wechsel auf `.unauthenticated`.
        //
        // Consolidated to
        // `performFullLocalLogout(reason: .accountDeleted)`. The helper
        // adds the outbox + GLP-1 wipe (the only delete-specific extras)
        // on top of the shared cleanup. Pre-v0.7.0 this hook was missing
        // the on-device AI caches, avatar PNG cache, HK diagnostics
        // counters, and the server-stats repo invalidation that the
        // switch-server path already had.
        authStore.localCleanupHook = { [weak self] in
            await self?.performFullLocalLogout(reason: .accountDeleted)
        }

        // User-initiated sign-out also routes
        // through the shared cascade. Pre-v0.7.0 this path only ran the
        // `AuthService.onLogoutCleanup` HK-anchor wipe — the on-device AI
        // caches, avatar PNG, Coach SwiftData transcript, and outbox
        // cipher key all survived a user-tap logout.
        authStore.onPostLogoutHook = { [weak self] in
            await self?.performFullLocalLogout(reason: .userInitiated)
        }
        Self.wireReplayAfterSignIn(authStore: authStore, replay: outboxReplay) { [weak self] in
            // Beta 328: the server's features right after the sign-in, not
            // only on the next cold start (``ServerCapabilityFreshness``).
            await self?.refreshServerCapabilitiesAfterSignIn()
            // #1741: the Apple Health switches this account had on.
            await self?.restoreHealthSyncSwitchesAfterSignIn()
        }
    }

    /// Clears only data surfaces admitted by APIClient's selected-record route
    /// policy. Session credentials, sync mode, device preferences, integrations,
    /// HealthKit cursors, local repositories, and outbox rows remain untouched.
    private func performSharingScopeCleanup() async {
        await endReadsAndPurgeCaches()

        let selectedRecordStores: [any LogoutClearable] = [
            dashboardStore,
            measurementsStore,
            medicationsStore,
            deliveryPreferencesStore,
            moodStore,
            moodTagCatalogStore,
            moodTagManagementStore,
            cycleStore,
            insightsStore,
            dailyBriefingStore,
            healthScoreStore,
            chartsStore,
            doctorReportStore,
            localDoctorReportStore,
            labsStore,
            customMetricsStore,
            illnessStore,
            seizuresStore,
            imagingStore,
            visitsStore,
            practitionersStore,
            vaccinationsStore,
            documentsStore,
            allergiesStore,
            familyHistoryStore,
            mentalHealthStore
        ]
        for store in selectedRecordStores {
            store.clearOnLogout()
        }
        serverStatsStores.clearOnLogout()
        // #193 — the Wallet card hangs on the record on screen: the card
        // goes and a run under way is cut off. Its ledger is per pass and stays.
        emergencyWalletStore.clearOnRecordChange()
        OnDeviceBriefingCache.shared.clearOnLogout()
        TrendObservationCache.shared.clearOnLogout()
    }
}

extension AppContainer {
    /// A sign-in drains the outbox at once. The server has just answered the
    /// login, so the pass needs no reachability probe of its own. Beside it,
    /// `alongside` runs (the server's features, beta 328).
    @MainActor
    static func wireReplayAfterSignIn(
        authStore: AuthStore,
        replay: OutboxReplayService,
        alongside: @escaping @Sendable () async -> Void = {}
    ) {
        authStore.onSignedInHook = {
            async let drained: Void = replay.runAfterSignIn()
            async let other: Void = alongside()
            _ = await (drained, other)
        }
    }
}

/// **The owner-bound sign-out wipes that need a later store.**
///
/// Both sign-out hooks (`AuthService` for a tap and a deletion, `AuthStore`
/// for a 401) receive the leaving account's id, but the first is built with
/// the core infrastructure, before the HealthKit stores exist. The container
/// fills this slot once they do; both hooks run it.
final class OwnerPartitionCleanup: Sendable {
    typealias Work = @Sendable (String) async -> Void
    private let work = Mutex<Work?>(nil)

    func install(_ work: @escaping Work) {
        self.work.withLock { $0 = work }
    }

    func run(previousUserID: String?) async {
        guard let previousUserID, let work = work.withLock({ $0 }) else { return }
        await work(previousUserID)
    }
}

extension AppContainer {
    /// HealthLog #1741 — every sign-out forces the mood, medication and ECG
    /// switches off so another account inherits nothing. The account that had
    /// them on gets them back here, at its next sign-in; each store decides
    /// from its per-account memory (server and user id), so another account
    /// finds nothing and its switches stay off.
    func restoreHealthSyncSwitchesAfterSignIn() async {
        await moodHealthSyncStore.restoreRememberedChoice()
        await medicationHealthSyncStore.restoreRememberedChoice()
        await ecgHealthSyncStore.restoreRememberedChoice()
    }
}
