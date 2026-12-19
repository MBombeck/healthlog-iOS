import Foundation

/// **The app's half of the demonstration mode** (``DemoMode`` holds the
/// switch and the network guard).
///
/// Wires the fixture world in as the demo server, starts the demo from the
/// onboarding, and ends it with nothing left behind.
enum DemoSession {
    /// The sign-in the demo performs against its own, on-device server.
    static let accountEmail = "demo@example.com"

    /// UserDefaults keys that existed in the app's domain before the demo
    /// started. Everything else the demo leaves there is removed when it ends.
    static let priorDefaultsKeysKey = "hl.demo.priorDefaultsKeys"

    /// Installs the guard for `URLSession.shared` and makes the fixture world
    /// answer the demo host. Called once at launch, before any session exists.
    static func install() {
        DemoMode.responder = { request in
            // A write the session keeps, else the fixtures with the
            // session's changes worked in (`DemoWorld`).
            let answer = DemoWorld.shared.answerWrite(request) ?? {
                let fixture = FixtureRouter.answer(for: request)
                return DemoWorld.shared.patchRead(request, DemoMode.Answer(
                    status: fixture.status, contentType: fixture.contentType, body: fixture.body,
                    tail: fixture.tail, tailDelay: fixture.tailDelay
                ))
            }()
            return DemoMode.Answer(
                status: answer.status,
                contentType: answer.contentType,
                body: presentable(answer.body),
                tail: answer.tail.map(presentable),
                tailDelay: answer.tailDelay
            )
        }
        DemoMode.installGlobalGuard()
        #if DEBUG
            DemoMode.blocksAllNetwork = ProcessInfo.processInfo.arguments.contains("-uitest-offline")
        #endif
    }

    /// The fixture account introduces itself as a test fixture; the demo
    /// account says what it is, in the app's language.
    static func presentable(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        let renamed = DemoWorld.translated(text)
            .replacingOccurrences(of: "Hermetic Tester", with: "Demo")
            .replacingOccurrences(of: "hermetic@uitest.local", with: accountEmail)
            .replacingOccurrences(of: "\"username\":\"hermetic\"", with: "\"username\":\"demo\"")
            .replacingOccurrences(of: "\"username\": \"hermetic\"", with: "\"username\": \"demo\"")
        return Data(renamed.utf8)
    }

    // MARK: - Launch

    /// A demo whose end was interrupted (the app quit half way) leaves the
    /// switch and the address disagreeing. Either half alone is no demo: the
    /// credentials go, the switch goes, and the onboarding starts again.
    /// Runs before the first `AppEnvironment.resolve`.
    ///
    /// - Returns: `true` when a half-ended demo was found, so the container
    ///   runs the full teardown once it exists.
    @discardableResult
    static func reconcileAtLaunch(keychain: KeychainStoring, defaults: UserDefaults = .standard) -> Bool {
        let stored = keychain.getString(forKey: KeychainKey.serverURL).flatMap(URL.init(string:))
        let addressIsDemo = DemoMode.isDemoAddress(stored)
        let switchIsOn = defaults.bool(forKey: DemoMode.activeDefaultsKey)
        guard addressIsDemo != switchIsOn else { return false }
        wipeKeychain(keychain, includingAddress: addressIsDemo)
        wipeDefaults(defaults)
        return true
    }

    // MARK: - Residue

    /// The account keys of the keychain. The address goes only when it is
    /// the demo's own.
    static func wipeKeychain(_ keychain: KeychainStoring, includingAddress: Bool) {
        var keys = [
            KeychainKey.authToken,
            KeychainKey.refreshToken,
            KeychainKey.refreshTokenExpiresAt,
            KeychainKey.refreshTokenExpiryStalled,
            KeychainKey.accessTokenExpiresAt,
            KeychainKey.credentialHostFingerprint,
            KeychainKey.userID,
            KeychainKey.lastSessionUserID,
            KeychainKey.userDisplayName,
            KeychainKey.deviceID,
            KeychainKey.outboxPayloadKey
        ]
        if includingAddress {
            keys += [
                KeychainKey.serverURL,
                KeychainKey.serverURLExplicitHostFingerprint,
                KeychainKey.serverAccessHeaders
            ]
        }
        for key in keys {
            try? keychain.remove(forKey: key)
        }
    }

    /// Notes which keys the app's defaults hold before the demo starts.
    static func recordPriorDefaults(_ defaults: UserDefaults = .standard) {
        let keys = Array(appDomain(defaults).keys)
        defaults.set(keys, forKey: priorDefaultsKeysKey)
    }

    /// Removes every key the demo added to the app's defaults, every key of
    /// the demo account's partitions, and the switch itself.
    /// Without the record (a demo a test seeded, or an earlier end that
    /// already removed it) only the demo account's own keys go.
    static func wipeDefaults(_ defaults: UserDefaults = .standard) {
        let prior = defaults.stringArray(forKey: priorDefaultsKeysKey).map(Set.init)
        let owner = FixtureSwitches.seededUserID
        for key in appDomain(defaults).keys {
            let addedByDemo = prior.map { !$0.contains(key) } ?? false
            if addedByDemo || key.contains(owner) {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.removeObject(forKey: priorDefaultsKeysKey)
        DemoMode.setActive(false, defaults: defaults)
    }

    /// The app's own persistent domain (not the global or argument domains).
    /// A suite in a test reads as its own domain.
    private static func appDomain(_ defaults: UserDefaults) -> [String: Any] {
        if defaults === UserDefaults.standard, let bundleID = Bundle.main.bundleIdentifier {
            return defaults.persistentDomain(forName: bundleID) ?? [:]
        }
        return defaults.dictionaryRepresentation()
    }
}

// MARK: - Start and end

extension AppContainer {
    /// **"Try without a server."** Starts the demonstration: the switch goes
    /// on first (from here no request can leave the device), then the demo
    /// address is adopted like any server, which tears down whatever an
    /// earlier account left behind, then the app signs in to it and goes
    /// straight to the start page. The onboarding's device steps (Apple
    /// Health, notifications) are skipped: the demo asks the device for
    /// nothing.
    ///
    /// - Returns: `false` when the demo could not start; nothing of it is
    ///   left then.
    @discardableResult
    func enterDemo() async -> Bool {
        if !DemoMode.isActive { DemoSession.recordPriorDefaults() }
        DemoWorld.shared.reset()
        DemoMode.setActive(true)
        do {
            try await adoptServerAddressFromSignIn(DemoMode.baseURL)
        } catch {
            await endDemo()
            return false
        }
        // The sign-in runs the real path against the demo's own server.
        await authStore.login(email: DemoSession.accountEmail, password: "demo-account")
        switch authStore.phase {
        case .authenticating, .authenticated:
            // The first-sync banner speaks about Apple Health, which the demo
            // never reads.
            UserDefaults.standard.set(true, forKey: FirstLoginSyncBanner.completedDefaultsKey)
            authStore.completeOnboarding()
            await fillDemoWidgetData()
            return true
        case .unknown, .unauthenticated:
            await endDemo()
            return false
        }
    }

    /// **The widgets of the demo.** After a real sign-in the App Group
    /// snapshot fills as the stores behind it load (doses and adherence,
    /// mood, score, the newest reading), each through its own widget hook.
    /// The demo loads those stores right away, through the same hooks, and
    /// waits until the snapshot is written, so the Home and Lock Screen
    /// widgets show the demo's day instead of "Nothing due". The teardown's
    /// widget reset empties it again when the demo ends.
    func fillDemoWidgetData() async {
        async let medications: Void = medicationsStore.load(force: true)
        async let mood: Void = moodStore.load()
        async let score: Void = healthScoreStore.load()
        async let readings: Void = measurementsStore.load()
        _ = await (medications, mood, score, readings)
        await widgetSnapshotWriter.drainPendingWrites()
    }

    /// **"End demo."** Also what sign-out and account deletion do inside the
    /// demo. The full account-deletion teardown (caches, stores, outbox, AI
    /// state, notifications, widgets), the credentials, the address, every
    /// default the demo wrote, and last the switch. The onboarding starts
    /// again at the server address, and a real sign-in afterwards finds
    /// nothing of the demo.
    func endDemo() async {
        guard await authStore.beginAuthenticationTransition() else { return }
        defer { authStore.finishAuthenticationTransition() }
        await tearDownDemo()
        authStore.returnToSignIn()
    }

    /// The teardown without the account boundary, for ``endDemo()`` and for
    /// a half-ended demo found at launch.
    func tearDownDemo() async {
        let owner = keychain.getString(forKey: KeychainKey.userID) ?? FixtureSwitches.seededUserID
        await performFullLocalLogout(reason: .accountDeleted)
        _ = try? await auth.invalidateAndWipeSessionCredentials()
        await authStore.runDeletedAccountOwnerCleanup(previousOwner: owner)
        HKReadinessStore.clearPersisted(for: owner)
        ServerFeatureKeys.forget()
        DemoSession.wipeKeychain(keychain, includingAddress: true)
        DemoSession.wipeDefaults()
        DemoWorld.shared.reset()
        onboardingDraft.server = ServerAddressDraft()
        await reloadEnvironment()
    }
}
