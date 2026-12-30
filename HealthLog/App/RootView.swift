import AppIntents
import SwiftUI
#if canImport(LocalAuthentication)
    import LocalAuthentication
#endif

struct RootView: View {
    // `authStore` + `disclaimerAck` are package-internal (not `private`) so the
    // `RootView+DisclaimerGate.swift` extension can read the phase + ack state.
    @Environment(AuthStore.self) var authStore
    @Environment(SettingsStore.self) private var settings
    @Environment(AppRouter.self) private var router
    @Environment(HKReadinessStore.self) private var hkReadiness
    /// Trägt die Frage vor allen anderen: kennt diese Installation
    /// überhaupt eine Serveradresse? Siehe ``needsServerAddressGate``.
    @Environment(BackendAvailability.self) private var backendAvailability
    @Environment(DisclaimerAckStore.self) var disclaimerAck
    /// Parity item 2.3 — package-internal so `RootView+MfaEnrollmentGate.swift`
    /// can read the resolved forced-enrolment state.
    @Environment(MfaEnrollmentGateStore.self) var mfaEnrollmentGate
    @Environment(CelebrationCoordinator.self) private var celebration
    // Non-private so the `RootView+MfaEnrollmentGate.swift` extension can read
    // the environment (it needs `environment.baseURL` to build the enrolment
    // destination), matching the `authStore` / `disclaimerAck` precedent above.
    @Environment(\.appContainer) var container
    @Environment(\.scenePhase) private var scenePhase
    /// The window's size class, handed to the sheets under it as the class of
    /// the presenting window (``HLSheetSizing``).
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var locked: Bool = false
    /// Decides when the lock is due (only a real background trip,
    /// never right after an in-process sign-in). See ``AppLockClock``.
    @State private var lockClock = AppLockClock()
    @State private var unlockInFlight: Bool = false
    @State private var didActivateHKBackground: Bool = false
    /// The locked session's own sign-out, behind the same destructive
    /// confirmation as Settings and the MFA gate. The lock screen is the one
    /// place a tap is most likely to be accidental (the phone is in a pocket,
    /// the user is aiming at Unlock), and it was the one place that signed out
    /// on contact.
    @State private var lockLogoutConfirmation = LogoutConfirmationState()

    /// - Parameter initiallyLocked: ``AppLockClock/startsLocked(phase:lockEnabled:)``
    ///   at the moment the window is created.
    init(initiallyLocked: Bool = false) {
        _locked = State(initialValue: initiallyLocked)
    }

    var body: some View {
        #if DEBUG
            // CYC-1 verify seam: render the real CycleScreen container chrome on
            // the Metal path (the `drawingGroup` clip only shows on Metal, not in
            // ImageRenderer/SwiftUI previews) so the hero-ring un-clip can be
            // screenshot-verified in situ. Launch with `-cycle-ring-verify`. The
            // `@ViewBuilder` keeps the release root un-erased (no `AnyView`).
            if ProcessInfo.processInfo.arguments.contains("-cycle-ring-verify") {
                CycleScreenRingHostPreview(colorScheme: .dark)
            } else if ProcessInfo.processInfo.arguments.contains(HLBuildingBlockGallery.launchArgument) {
                // The building blocks on one page, for the screenshot sweep.
                HLBuildingBlockGallery()
            } else if ProcessInfo.processInfo.arguments.contains(HLChartBlocksGallery.launchArgument) {
                // The chart, header and glass blocks, for the screenshot sweep.
                HLChartBlocksGallery()
            } else if ProcessInfo.processInfo.arguments.contains(SetupShotsHost.launchArgument) {
                // Server 1.50: the setup flow and the setup card, for pictures.
                SetupShotsHost()
            } else if let reason = RootPrivacyShield.shotReason(arguments: ProcessInfo.processInfo.arguments) {
                // The lock screen and the switcher cover, for pictures.
                RootPrivacyShield(reason: reason, onUnlock: {}, onSignOut: {})
            } else {
                rootBody
            }
        #else
            rootBody
        #endif
    }

    private var rootBody: some View {
        RootPrivacyComposition(
            resolution: RootPrivacyShieldPolicy.resolve(
                sceneIsActive: scenePhase == .active,
                biometricLocked: locked
            ),
            shield: { reason in
                RootPrivacyShield(
                    reason: reason,
                    onUnlock: { Task { await tryUnlock() } },
                    onSignOut: { lockLogoutConfirmation.request() }
                )
                .hlLogoutConfirmation($lockLogoutConfirmation) { await authStore.logout() }
            },
            content: {
                ZStack {
                    unprotectedRootBody
                    // Health feedback stays inside the content. When the
                    // biometric lock wins, this subtree (an open celebration
                    // included) is unmounted before the shield is composed.
                    if let record = celebration.current {
                        CelebrationOverlay(record: record) {
                            celebration.dismiss()
                        }
                        .transition(.opacity)
                    }
                }
            }
        )
        // An inactive or backgrounded scene keeps this tree; the scene's
        // cover window hides it above every presentation (`HLSceneDelegate`).
        .environment(\.hlPresentingSizeClass, horizontalSizeClass)
        .animation(.easeInOut(duration: 0.3), value: phaseKey)
        .animation(.easeInOut(duration: 0.2), value: scenePhase == .active)
        .animation(.easeInOut(duration: 0.3), value: needsServerAddressGate)
        .animation(.easeInOut(duration: 0.3), value: needsDisclaimerGate)
        .animation(.easeInOut(duration: 0.3), value: needsMfaEnrollmentGate)
        .animation(.easeInOut(duration: 0.2), value: locked)
        .animation(.easeInOut(duration: 0.2), value: celebration.current?.id)
        .onChange(of: scenePhase) { _, newPhase in
            handle(scenePhase: newPhase)
        }
        .task(id: phaseKey) {
            // An authentication change retires the foreground
            // generation. A pass that started under the previous account is
            // cancelled and drained here, and anything of it that is merely
            // *late* is refused publication by the session it captured. This is
            // the only statement every authenticated-phase transition reaches.
            ForegroundCoordinator.shared.retire()
            // 1.7: today's doses first, before the profile and the rest.
            container?.revalidateDoseStateOnOpen()
            // The stacks live in the container's router; a sign-out
            // starts the next session at the root, not on the last page.
            if case .unauthenticated = authStore.phase { router.resetNavigationForSignOut() }
            await RootLaunchSequence.run(
                unlock: { await performInitialAuthIfNeeded() },
                openRequested: {
                    consumePendingDeepLinkIfAuthenticated()
                    consumePendingCaptureRequestIfAuthenticated()
                },
                load: { await loadAfterAuthentication() }
            )
        }
    }

    /// Everything the app loads and arms for a signed-in account, after what
    /// the person asked for (``RootLaunchSequence``).
    private func loadAfterAuthentication() async {
        await loadProfileOnAuthenticationIfNeeded()
        scheduleBackgroundWakesIfSignedIn()
        await activateHealthKitBackgroundIfReady()
        await refreshLaunchGatesIfReady()
        // The dose and State-of-Mind observers are no longer
        // armed here: `AppContainer.armOptInHealthObserversAtLaunch()`.
        await activateWorkoutHealthSyncIfReady()
        await activateEcgHealthSyncIfReady()
        // #316: last, so its one read holds nothing back.
        if case .authenticated = authStore.phase { await container?.reviewRetiredCuffReadings() }
    }

    private var unprotectedRootBody: some View {
        ZStack {
            HLColor.background.ignoresSafeArea()
            switch authStore.phase {
            case .unknown:
                LoadingScreen()
            case .unauthenticated, .authenticating:
                // `.authenticating` keeps `OnboardingFlow` mounted across the
                // server-branch login boundary so the HealthKit + Notifications
                // permission steps actually render. The promotion to
                // `.authenticated(user)` is driven from
                // `OnboardingFlow.advanceFromNotifications` once those steps
                // complete. Closes iOS issue #10 (B).
                OnboardingFlow()
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            case .authenticated:
                // v1.18.6 + G7 — the one-time
                // medical-disclaimer ack is a GATE in FRONT of the product, not a
                // sheet over an already-mounted shell. Matching web ("acknowledge
                // on Get-started, BEFORE the wizard proceeds"), an authenticated
                // user whose server `disclaimerAcknowledged` is false sees the
                // blocking, non-dismissible disclaimer BEFORE the dashboard/shell.
                // `AuthenticatedShell` is not constructed behind the gate, so the
                // product is genuinely unreachable until ack. After ack
                // (server-persisted), the gate flips and the shell mounts.
                //
                // Fail-soft: the gate only shows once the ack read RESOLVED
                // (`hasLoaded`) AND the resolved value is a definitive
                // not-acknowledged — a transient `/me` error leaves `hasLoaded`
                // unchanged, so a network blip can NEVER lock the user out.
                if needsServerAddressGate {
                    // **Die Adressfrage steht vor dem Produkt.**
                    //
                    // Eine angemeldete Installation ohne hinterlegte Adresse ist
                    // nicht „frisch", sondern übernommen: bis b248 brachte die
                    // App eine eingebaute Adresse mit, seit b249 kommt sie
                    // ausschließlich aus dem Schlüsselbund. Wer vorher den
                    // eingebauten Standard benutzt hat, hat dort nie etwas
                    // hinterlegt. Dieselbe Lage entsteht bei einer
                    // Wiederherstellung ohne Schlüsselbund-Übernahme (der
                    // Eintrag ist `…ThisDeviceOnly`) oder wenn der Eintrag
                    // gelöscht wurde. Statt eine Hülle zu zeigen, in der jede
                    // Fläche mit `serverNotConfigured` scheitert, fragen wir
                    // nach der Adresse — und sagen dazu, warum.
                    //
                    // Die Anmeldung bleibt dabei bestehen: es fehlt die Adresse,
                    // nicht die Sitzung.
                    ServerURLStep(
                        onContinue: {},
                        notice: "onboarding.serverurl.recovery.notice"
                    )
                    .transition(.opacity)
                } else if needsDisclaimerGate {
                    MedicalDisclaimerAckSheet(
                        onAcknowledge: { await acknowledgeDisclaimer() },
                        isSubmitting: disclaimerAck.isAcknowledging,
                        errorMessage: disclaimerAck.error?.userFacingDescription
                    )
                    .transition(.opacity)
                } else if needsMfaEnrollmentGate, let destination = mfaEnrollmentDestination {
                    // Parity item 2.3 — operator-enforced MFA. Same "gate in
                    // front of the product" shape as the disclaimer above: the
                    // shell is not constructed behind it. Web's equivalent is
                    // the `/enroll-mfa` interstitial the proxy redirects to.
                    // Sign-out is the one escape, exactly as on web, so the user
                    // is gated but never trapped.
                    MfaEnrollmentGateSheet(
                        destination: destination,
                        requiredSince: mfaEnrollmentGate.requiredSinceDueAt,
                        isRechecking: mfaEnrollmentGate.isRechecking,
                        recheckFoundNoFactor: mfaEnrollmentGate.recheckFoundNoFactor,
                        onRecheck: { await recheckMfaEnrollment(userInitiated: $0) },
                        onSignOut: { await authStore.logout() }
                    )
                    .transition(.opacity)
                } else {
                    AuthenticatedShell()
                        .transition(.opacity)
                }
            }
        }
    }

    /// v1.15 W-WORKOUT — start collecting `HKWorkout` and uploading it to the
    /// server so the existing Workouts UI populates. Always-on (workouts are a
    /// core surface, not toggle-gated) — kicked once the user is authenticated
    /// and a container exists; the observer doesn't survive process death, so we
    /// restart it on every launch. Idempotent (the importer no-ops a second
    /// start) and HK-permission-safe (the anchored query just returns nothing
    /// when HK is unauthorised). The post-ingest hook revalidates the Workouts list so freshly
    /// imported workouts surface without a manual pull-to-refresh.
    /// Background/cold-launch ownership is wired independently in
    /// `AppContainer.wireWorkoutBackgroundSync`; this remains the foreground
    /// observer activation and re-auth migration route.
    private func activateWorkoutHealthSyncIfReady() async {
        guard case .authenticated = authStore.phase,
              let container,
              let healthKit = container.healthKit else { return }
        // W-B182 (AUDIT-WORKOUTS-RCA fix #2) — one-shot workout-read re-auth for
        // returning users onboarded before workout read joined `defaultReadTypes`
        // (b171). Runs at most once per user; no-op for users who never connected
        // HK or who already determined workout read. Must precede the importer
        // start so the first sweep can actually see history once granted.
        //
        // When the migration actually ran for a returning user, force a
        // full workout re-sweep: a pre-b182 build may have advanced the workout
        // anchor over an empty (read-unauthorized) sweep, masking all history
        // permanently. Re-auth alone wouldn't recover it (an incremental sweep
        // from the masked anchor sees nothing); resetting the anchor backfills.
        let didReAuthWorkoutRead = await hkReadiness
            .requestWorkoutReadAuthorizationMigrationIfNeeded()
        let userID = container.keychain.getString(forKey: KeychainKey.userID)
        let workoutsStore = container.serverStatsStores.workouts
        await healthKit.startWorkoutImportIfNeeded(
            repo: container.serverStatsRepos.workouts,
            userID: userID,
            forceFullSweep: didReAuthWorkoutRead,
            onIngest: { @Sendable in
                await workoutsStore.revalidateIfStale()
            }
        )
        // Start the always-on categorical-EVENT importer (heart-
        // rhythm + mobility + audio-exposure events). The uploader is attached
        // during AppContainer composition, well before this auth-gated path, so
        // the importer always has a live upload sink here.
        await healthKit.startEventImportIfNeeded(userID: userID)
    }

    /// Run one ECG sweep on the transition into `.authenticated`, when
    /// the device-local upload switch is on. There is no observer to restore:
    /// the ECG path deliberately holds no background subscription (see
    /// ``AppContainer/refreshHealthKitDailyStatsForToday(force:)``), so this
    /// launch pass plus the foreground tick are the whole schedule. No-op when
    /// the switch is off.
    private func activateEcgHealthSyncIfReady() async {
        guard case .authenticated = authStore.phase,
              let container else { return }
        await container.ecgHealthSyncStore.activateIfEnabled()
    }

    /// Load the profile on the phase transition into `.authenticated` so
    /// `profile.avatarUrl` (the `DashboardHeader` avatar dependency) resolves
    /// right after an in-session re-login (`clearOnLogout()` wiped `profile`,
    /// which blanked the avatar for minutes) and on a cold launch alike.
    /// The one profile load of a launch: `preWarmAvatarOnLaunch()` no longer
    /// loads the profile itself (D5 #2), so a cold launch loads it here, once.
    private func loadProfileOnAuthenticationIfNeeded() async {
        guard case .authenticated = authStore.phase,
              let container,
              settings.profile == nil else { return }
        // Load the server module map alongside the profile so module-gated
        // surfaces resolve on the same authentication tick. Fail-open inside the
        // gate (all modules on) so a network blip never hides a valid surface.
        // The two are independent and share one `/api/auth/me` (D5 #2), so they
        // run side by side instead of one after the other.
        let settings = settings
        let moduleGate = container.moduleGate
        async let profile: Void = settings.load()
        async let modules: Void = moduleGate.load()
        _ = await (profile, modules)
        container.cycleGate.refresh() // server `cycle` flag may now win
        container.preWarmAvatarOnLaunch()
    }

    /// The launch gates that read their own slice of `/api/auth/me`: push
    /// registration, the disclaimer, the forced second factor and the setup
    /// tour. None waits on another, so they run side by side (D5 #2): the
    /// second-factor gate used to wait for every gate before it, and against a
    /// slow server (20 s timeout per read) it resolved late enough to push an
    /// already used shell aside. They share the client's one `/api/auth/me`
    /// snapshot instead of four round trips.
    ///
    /// The setup tour is server-authoritative and owner-bound (25-03): a
    /// completed answer from another device or the web wins over a stale
    /// local cache, cached under this account. Push registration re-sends the
    /// APNs token only when it changed (`NotificationService.didRegister`).
    private func refreshLaunchGatesIfReady() async {
        guard case .authenticated = authStore.phase, let container else { return }
        let disclaimer = disclaimerAck
        let mfa = mfaEnrollmentGate
        let tour = container.onboardingTourStore
        let owner = authStore.authenticatedRouteOwner
        async let ack: Void = disclaimer.refresh()
        async let enrolment: Void = mfa.refresh()
        async let setup: Void = tour.refresh(owner: owner)
        #if canImport(UserNotifications) && canImport(UIKit)
            let notifications = container.notifications
            async let push: Void = notifications.registerForRemoteNotificationsIfAuthorized()
            _ = await (ack, enrolment, setup, push)
        #else
            _ = await (ack, enrolment, setup)
        #endif
    }

    /// Cold-Start-from-Tap: User hat auf einen Push-Banner getapped, App war
    /// noch nicht authentifiziert → DeepLinkRouter hat die Route in
    /// \`AppRouter.pendingRoute\` geparkt. Sobald wir hier in der \`.authenticated\`-
    /// Phase landen, konsumieren wir die Route. Idempotent.
    private func consumePendingDeepLinkIfAuthenticated() {
        guard case .authenticated = authStore.phase else { return }
        router.consumePendingRoute()
    }

    /// Consume a one-shot "Erfassen" control marker.
    /// The `OpenCaptureIntent` (Control Center / Action Button) drops a marker
    /// into the shared App Group; here, on every foreground / launch tick, we
    /// pick it up and ask the router to surface the capture picker. One-shot +
    /// stale-guarded inside ``CaptureRequestStore`` so it fires once per tap
    /// and never on an unrelated later launch. Authenticated-only
    /// (``RootLaunchSequence/captureRequest(phase:store:now:)``).
    private func consumePendingCaptureRequestIfAuthenticated() {
        guard let request = RootLaunchSequence.captureRequest(phase: authStore.phase) else { return }
        // The marker now carries the target surface so the
        // shared one-shot hand-off routes a capture tap to the capture picker
        // and a mood-control tap to the mood quick-entry sheet.
        switch request.surface {
        case .capture:
            router.requestCapture()
        case .mood:
            router.requestMoodQuickEntry()
        case .medication:
            // v0.14.x Q — Home-Screen Quick Action "Log an intake" → the
            // medication quick-intake confirm sheet (same surface the central
            // CapturePicker's `.medication` row hands off to).
            router.requestMedicationQuickIntake()
        }
    }

    /// Re-Entry-Pfad: User ist bereits onboarded + HK-berechtigt → BG-Deliveries
    /// reaktivieren, sonst feuern `HKObserverQuery` und `BGProcessingTask` nicht.
    /// Onboarding selbst ruft `activateHealthKitBackground()` direkt nach Consent — diese
    /// Methode hier ist nur für den Cold-Start-Pfad zuständig.
    ///
    /// **Readiness statt body-mass-proxy:** Der pre-v0.4.1-Check
    /// las `authorizationStatus(for: HKQuantityType(.bodyMass)) == .sharingAuthorized`
    /// als Proxy für "User hat den HK-Sheet gesehen". Das war fragile (F1 §R2):
    /// User, die nur Reads gewährt + Body-Mass-Write abgelehnt haben (typisches
    /// Pattern bei Wage-Drittapp-Nutzern), schlüpften durch und bekamen jeden
    /// Cold-Start einen lautlosen Skip der BG-Reaktivierung. Jetzt läuft der
    /// Check über `HKReadinessStore.refresh()` (echter Status-Query) +
    /// `state.isFullyGranted || partiallyGranted` (mindestens irgendwas gewährt
    /// → BG-Deliveries scharfschalten, der Rest wird durch den Connect-Banner
    /// gefixt).
    private func activateHealthKitBackgroundIfReady() async {
        guard !didActivateHKBackground,
              case .authenticated = authStore.phase,
              let container else { return }
        // Real-Status-Check (statt body-mass-proxy). `refresh()` ist idempotent
        // und schreibt nur den `state`-Enum — billig genug für jeden task-id-Hop.
        await hkReadiness.refresh()
        // Aktiviere BG-Deliveries, sobald der Auth-Sheet je lief — auch bei
        // `.denied` (nur WRITE abgelehnt: die READ-Streams fliessen trotzdem und
        // MÜSSEN im Background gepullt werden). Die Wakes selbst reiht
        // `scheduleBackgroundWakesIfSignedIn()` für jede Anmeldung ein; hier geht
        // es nur noch um die HealthKit-Deliveries. `.notRequested` (Sheet nie
        // gezeigt) bleibt der einzige Skip.
        let shouldReactivate = hkReadiness.hasEverRequestedAuthorization
        guard shouldReactivate else {
            // connectionLabel is an enum-derived status label — operator-grade.
            // swiftlint:disable:next hllog_public_privacy_interpolation
            HLLog.healthKit.debug("HK-BG-Reaktivierung übersprungen — Status: \(hkReadiness.connectionLabel, privacy: .public).")
            return
        }
        didActivateHKBackground = true
        // Restored Backfill-Window-Cutoff aus UserDefaults applizieren, BEVOR die
        // BG-Deliveries den ersten ObserverQuery ausloesen. Bei einem User, der
        // schon einen Anchor hat, ist das Predicate ohnehin no-op (HK ignoriert
        // es). Bei einem User dessen App geloescht + frisch installiert wurde,
        // erinnert sich UserDefaults nicht — restore liefert nil und wir machen
        // Default-Verhalten.
        await container.restoreHealthKitBackfillWindow()
        // This is the `coldActivation` trigger and it
        // is now named as one. The trigger is spelled out rather than inferred:
        // the budget the pass runs under (four pages per type, a first history
        // import permitted) and the capability set it plans are both resolved
        // from this value, and a cold launch plans *everything* — which is why
        // `HealthSyncCompositionPlan.installed(for: .coldActivation)` could only
        // move in the commit that changed this line.
        await container.activateHealthKitBackground(for: HealthSyncTrigger.coldActivation)
    }

    /// Arms both background wakes for every signed-in person. Reminders, the
    /// outbox and the widget and watch snapshots ride these wakes and need no
    /// HealthKit, so the HealthKit activation below no longer owns the first
    /// submit. A repeat submit is absorbed by the scheduler.
    private func scheduleBackgroundWakesIfSignedIn() {
        guard let container else { return }
        switch authStore.phase {
        case .authenticated:
            container.backgroundSync.scheduleBackgroundWakes()
        case .unknown, .unauthenticated, .authenticating:
            break
        }
    }

    /// **Die Adressfrage steht vor dem Produkt.** `true`, wenn eine
    /// angemeldete Installation keine Serveradresse (mehr) kennt.
    var needsServerAddressGate: Bool {
        Self.needsServerAddressGate(
            phase: authStore.phase,
            hasServerAddress: backendAvailability.hasServerAddress
        )
    }

    /// Reine Form von ``needsServerAddressGate`` — ohne View-Baum testbar.
    ///
    /// Nur `.authenticated` wird abgefangen. `.unauthenticated` /
    /// `.authenticating` sind ausgenommen, weil dort ohnehin `OnboardingFlow`
    /// läuft, der die Adressfrage selbst vorzieht
    /// (``OnboardingFlow/resolveStep(_:hasServerAddress:phase:)``)
    /// — zwei Gates auf derselben Frage wären ein Sprung im Bild.
    nonisolated static func needsServerAddressGate(
        phase: AuthStore.Phase,
        hasServerAddress: Bool
    ) -> Bool {
        guard !hasServerAddress else { return false }
        switch phase {
        case .authenticated: return true
        case .unknown, .unauthenticated, .authenticating: return false
        }
    }

    private var phaseKey: String {
        switch authStore.phase {
        case .unknown: "unknown"
        case .unauthenticated: "unauth"
        case .authenticating: "authenticating"
        case .authenticated: "auth"
        }
    }

    private func performInitialAuthIfNeeded() async {
        guard lockClock.authPhaseChanged(
            to: authStore.phase,
            lockEnabled: settings.biometricLockEnabled
        ) else {
            holdRequestsUntilLockDecided()
            return
        }
        locked = true
        holdRequestsUntilLockDecided()
        await tryUnlock()
    }

    /// Hand the foreground to its single owner.
    ///
    /// Synchronous, because this scene-phase handler is: a boundary that had to
    /// be awaited from here would get a fire-and-forget `Task` wrapped around
    /// it, which is precisely the untracked sibling this plan removes. The
    /// coordinator owns the one task, cancels and drains whichever pass preceded
    /// it, and closes `foreground.pass` on every exit.
    ///
    /// The lease is the account this pass belongs to. `nil` for `.unknown`,
    /// where there is no server session to become stale against;
    /// a `nil` lease leaves the pass fenced by its own generation and by
    /// cancellation, which is the whole of what those phases can be stale on.
    private func startForegroundPass() {
        guard let container else { return }
        var lease: AuthenticatedSessionLease?
        if let owner = AuthStore.sessionOwner(in: authStore.phase) {
            lease = authStore.captureAuthenticatedSession(ownerID: owner)
        }
        ForegroundCoordinator.shared.begin(
            ForegroundPassPlan.make(
                container: container,
                authStore: authStore,
                settings: settings,
                hkReadiness: hkReadiness
            ),
            lease: lease
        )
    }

    private func handle(scenePhase newPhase: ScenePhase) {
        switch newPhase {
        case .background, .inactive:
            // Work that carries no trigger of its own is labelled by the
            // app state, so a late post after a wake is no longer `foreground`.
            if newPhase == .background {
                SyncTriggerContext.shared.noteApplicationState(backgrounded: true)
                // M4: the refresh request is renewed against the doses the
                // app knows now, so it can land shortly before the next one.
                scheduleBackgroundWakesIfSignedIn()
            }
            // Only `.background` starts the lock clock; `.inactive`
            // (a system dialog over the app, or the Face ID sheet itself) does
            // not. `lockBusy` keeps the lock's own sheet from re-arming it.
            _ = lockClock.scenePhaseChanged(
                to: newPhase,
                now: .now,
                eligible: authStore.phase.isUnlockEligible,
                lockEnabled: settings.biometricLockEnabled,
                lockBusy: locked || unlockInFlight
            )
            holdRequestsUntilLockDecided()
        case .active:
            // A tap on the "Erfassen" control foregrounds
            // the app (scenePhase → .active) rather than changing phaseKey, so
            // the capture-marker consume must run here too, not only in the
            // phaseKey task. One-shot + stale-guarded, so a no-op when no
            // marker is pending. Synchronous and router-bound, so it stays the
            // scene handler's own statement rather than a pass member.
            consumePendingCaptureRequestIfAuthenticated()
            SyncTriggerContext.shared.noteApplicationState(backgrounded: false)
            // 1.7: before the next frame, a stale dose state goes neutral and
            // its reload starts, outside the ordered pass.
            container?.revalidateDoseStateOnOpen()
            // Everything else this tick used to fan out into a dozen
            // free-standing `Task { … }` siblings now runs as one bounded,
            // ordered, fenced pass. The coordinator opens and closes
            // `foreground.pass`, cancels and drains the previous pass, and
            // refuses a publication from a session that has been superseded.
            startForegroundPass()

            guard authStore.phase.isUnlockEligible, settings.biometricLockEnabled else {
                locked = false
                _ = lockClock.scenePhaseChanged(
                    to: newPhase, now: .now, eligible: false, lockEnabled: false, lockBusy: false
                )
                holdRequestsUntilLockDecided()
                return
            }
            // Re-Auth nur, wenn die App tatsächlich im Hintergrund war UND die
            // Grace-Period überschritten ist (Cold-Start ist separat). Die Uhr
            // konsumiert den Stempel selbst — kein doppelter Task bei
            // schnellen ScenePhase-Cycles.
            guard lockClock.scenePhaseChanged(
                to: newPhase,
                now: .now,
                eligible: true,
                lockEnabled: true,
                lockBusy: locked || unlockInFlight
            ) else {
                holdRequestsUntilLockDecided()
                return
            }
            locked = true
            holdRequestsUntilLockDecided()
            Task { await tryUnlock() }
        @unknown default:
            break
        }
    }

    /// Keeps the router's one-shot requests parked while a lock is up or
    /// could still come, and lets them out in the same step that decides it.
    /// Called after every change of `locked` or of the lock clock.
    private func holdRequestsUntilLockDecided() {
        router.holdsRequests = lockClock.holdsRequests(locked: locked)
    }

    private func tryUnlock() async {
        guard !unlockInFlight else { return }
        unlockInFlight = true
        defer { unlockInFlight = false }

        let result = await BiometricGate.evaluate()
        switch result {
        case .success:
            locked = false
            lockClock.didUnlock()
            holdRequestsUntilLockDecided()
        case .unavailable:
            // Gerät hat kein Biometric / kein Passcode → Schutz nicht durchsetzbar.
            // Bewusst NICHT auto-unlocken: User muss explizit weiter.
            locked = true
        case .userCanceled, .failed:
            // Lock bleibt aktiv. User kann manuell erneut probieren.
            locked = true
        }
    }
}

private struct LoadingScreen: View {
    var body: some View {
        VStack(spacing: HLSpace.md) {
            Image(systemName: "heart.text.square.fill")
                // Cover-scale brand glyph (audit-01 H2 — was an off-scale,
                // unannotated 48pt; now the canonical `HLIconSize.cover`,
                // matching `PrivacyCoverView`).
                .font(.hlIcon(HLIconSize.cover, weight: .bold))
                .foregroundStyle(HLText.primary)
            ProgressView()
        }
    }
}

/// Compatibility surface for focused lock tests and previews. Production root
/// composition mounts `RootPrivacyShield` directly and never overlays this view
/// above an authenticated subtree.
struct LockOverlay: View {
    let onUnlock: () -> Void
    let onSignOut: () -> Void

    static let unlockButtonIdentifier = "lockOverlay.unlockButton"
    static let signOutButtonIdentifier = "lockOverlay.signOutButton"

    var body: some View {
        RootPrivacyShield(
            reason: .biometricLocked,
            onUnlock: onUnlock,
            onSignOut: onSignOut
        )
    }
}
