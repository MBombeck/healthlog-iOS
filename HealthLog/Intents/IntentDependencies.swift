import Foundation

/// Minimal dependency resolver for App Intents.
///
/// App Intents run **outside** a full app launch — Siri / Spotlight /
/// Shortcuts invoke `perform()` in a lightweight extension-like context
/// where the SwiftUI `AppContainer` (BGTask registration, SWR cache
/// open, store fan-out) is neither up nor needed. Standing up the whole
/// composition root from an intent would be both wasteful and risky
/// (BGTaskScheduler must register inside `didFinishLaunching`, which the
/// intent context isn't).
///
/// Instead we resolve the **same** repositories the app + the
/// notification action handler use — `MeasurementsRepository.create` and
/// `MedicationsRepository.recordFromReminder` — from the persistent
/// pieces only: the Keychain (auth token + server URL) and a recovered
/// Outbox. Writes therefore travel the identical server-first, optimistic,
/// idempotency-keyed, outbox-on-failure path. No parallel write path is
/// introduced.
///
/// **Auth:** `APIClient` reads the bearer token straight from the
/// Keychain on every request build, so an intent that resolves a fresh
/// `APIClient` is authenticated exactly when the user is signed in. When
/// no token is present the repo call 401s and the intent surfaces a
/// "sign in first" dialog rather than silently dropping the write.
///
/// **Outbox:** `OutboxQueue.makeWithRecovery()` opens the
/// outbox store in the **shared App Group container**
/// (`group.dev.healthlog.app`, see `OutboxStore.persistentStoreURL()`). When
/// this resolver runs inside the widget / Live-Activity extension process, that
/// is the *same* on-disk store the app opens — so a write that hits a network
/// error from an intent is durably enqueued into the one shared outbox and
/// replayed by the **app's** `OutboxReplayService` on the next foreground /
/// reachability tick, exactly-once via the shared idempotency key. The
/// extension only ever *appends* here; the app owns the drain (see the
/// concurrency note on `OutboxStore.persistentStoreURL()`). Before the fix the
/// extension enqueued into its own process-local sandbox outbox that nothing
/// ever drained, and offline "Genommen"/mood taps were permanently lost.
@MainActor
enum IntentDependencies {
    /// Resolve the shared dependency bundle for an intent perform. Cached
    /// for the lifetime of the process so two parameter resolutions in one
    /// invocation don't re-open the Outbox store.
    ///
    /// **Befund 2 (BUGHUNT-2-AUTH): the cache follows the server address.**
    /// The process is not short-lived: the widget extension and the app (Live
    /// Activity buttons, Siri) keep it for hours. A client built before a server
    /// change still addressed the old server, met the new server's credential
    /// binding and discarded the session that had just been signed in. The
    /// cached bundle is reused only while its origin is the stored one.
    static func resolve() -> Resolved {
        if let testOverride { return testOverride }
        return resolve(keychain: KeychainStore())
    }

    /// The resolution itself, with its seams (`resolve()` passes the live
    /// ones). Tests hand in an in-memory Keychain, a mock transport and an
    /// in-memory outbox.
    static func resolve(
        keychain: KeychainStoring,
        sessionConfiguration: URLSessionConfiguration = .default,
        makeOutbox: () -> OutboxQueue = { OutboxQueue.makeWithRecovery() }
    ) -> Resolved {
        let environment = AppEnvironment.resolve(keychain: keychain)
        let origin = CredentialHostBinding.origin(of: environment.baseURL)
        if let cached, cachedOrigin == origin { return cached }
        // Befund 1: an earlier build's cookie in this process's jar goes too.
        APIClient.purgeStoredCookies()
        let pinner = CertificatePinner(fromBundle: .main)

        // Security audit H1 — dieselbe Bedingung wie im App-Composition-Root
        // (`AppContainer.makeCoreInfra`), nur fuer die EXTENSION: `Bundle.main`
        // ist hier das Extension-Bundle, also faengt der Guard genau deren
        // eigene Pins ab. Die intents `perform()` schicken den geteilten
        // Bearer-Token + PHI (Medikamenteneinnahme, Blutdruck, Glukose,
        // Stimmung, Messwerte) an den eingerichteten Server.
        //
        // Ein Build OHNE Pinning ist gueltig (Selbst-Hoster ohne Pins →
        // System-Trust) und darf nicht crashen. Kaputt ist ein Build, der
        // Pinning deklariert und es unvollstaendig mitbringt — insbesondere
        // eine Extension-Info.plist, die die Pins des App-Targets nicht
        // gespiegelt hat.
        #if !DEBUG
            precondition(
                pinner.pinConfigurationIsValid,
                """
                Release-Extension mit unvollstaendiger TLS-Pin-Konfiguration gestartet \
                (\(pinner.pinnedHostSuffixes.count) Hosts, \(pinner.pinnedSPKIHashes.count) Pins, \
                well-formed: \(pinner.pinsAreWellFormed)). Wer pinnt, braucht beides: mindestens einen \
                Host in HLPinnedHosts UND mindestens \(CertificatePinner.minimumProductionPinCount) Pins \
                (Primaer + Backup) als 32-Byte-SHA-256-base64 in HLPinnedSPKIHashes — der \
                HealthLogWidgets-Block in Config/local.yml muss byte-gleich zum App-Target sein.
                """
            )
        #endif

        let api = APIClient(
            environment: environment,
            keychain: keychain,
            pinner: pinner,
            sessionConfiguration: sessionConfiguration,
            // #240: what the app last saw of the module map.
            moduleRoutes: ModuleRouteGate(modules: ModuleStateMirror.launchModules())
        )
        // Built at most once per process, also across a server change: the
        // outbox is the one shared queue, not bound to a server address.
        let outbox = cached?.outbox ?? makeOutbox()
        let resolved = Resolved(
            keychain: keychain,
            api: api,
            outbox: outbox,
            measurementsRepo: MeasurementsRepository(api: api, outbox: outbox),
            medicationsRepo: MedicationsRepository(api: api, outbox: outbox),
            moodRepo: MoodRepository(api: api, outbox: outbox),
            customMetricsRepo: CustomMetricsRepository(api: api, outbox: outbox, swr: customMetricsCatalogCache()),
            glucoseUnit: { accountGlucoseUnit() },
            accountUnits: { accountUnits() }
        )
        cached = resolved
        cachedOrigin = origin
        return resolved
    }

    /// `true` when an auth token is present — the intents gate on this so
    /// they can surface a "sign in first" dialog instead of firing a
    /// doomed 401.
    static func isSignedIn(_ resolved: Resolved) -> Bool {
        resolved.keychain.getString(forKey: KeychainKey.authToken) != nil
    }

    private static var cached: Resolved?
    /// The origin ``cached`` was built for.
    private static var cachedOrigin: String?

    /// Test seam: forget the cached bundle.
    static func resetCacheForTesting() {
        cached = nil
        cachedOrigin = nil
    }

    /// **1.5 SHORTCUT** — the SWR cache the custom-metric picker reads when the
    /// network is gone, so a shortcut set up earlier still offers its metrics
    /// offline. Only in the app process: the cache lives in the app's own
    /// Application Support (the same file `AppContainer` writes the
    /// `.customMetrics` list into), and the widget extension has neither that
    /// file nor a reason to open a SwiftData store in its tight memory budget.
    /// The store opens lazily on the first read (`SWRCoordinator(cacheTask:)`).
    private static func customMetricsCatalogCache() -> SWRCoordinator? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return SWRCoordinator(cacheTask: SWRCache.makeWithRecoveryTask(), reachability: Reachability())
    }

    /// **The unit a spoken glucose value is in: the account's.**
    ///
    /// First the account-scoped App-Group mirror (``SharedAccountPrefs``), the
    /// only copy the widget extension can see. Then, for an intent the system
    /// runs in the app process before the container copied that mirror across
    /// (the first run after an update), the app's own mirror of the same
    /// `/me` answer. Neither: mg/dL — what the server resolves an unset
    /// account to, and what every earlier build took.
    ///
    /// Read on every perform, not cached with the bundle: a unit changed in the
    /// app must be the unit the next spoken value is taken in.
    nonisolated static func accountGlucoseUnit(
        shared: SharedAccountPrefs = .live,
        appDefaults: UserDefaults = .standard
    ) -> GlucoseUnit {
        if let unit = shared.glucoseUnit() { return unit }
        let appMirror = appDefaults.string(forKey: appGlucoseUnitMirrorKey)
        return appMirror.flatMap(GlucoseUnit.init(rawValue:)) ?? .mgdL
    }

    /// **The unit system and weight unit a spoken weight or
    /// temperature is in: the account's.** Same order as the glucose unit: the
    /// account-scoped App-Group mirror, then the app's own mirrors (an intent in
    /// the app process before the first copy), else metric/kg — what every
    /// earlier build took. Glucose is filled in by ``Resolved/units()``.
    nonisolated static func accountUnits(
        shared: SharedAccountPrefs = .live,
        appDefaults: UserDefaults = .standard
    ) -> UnitPreferences {
        let system = shared.unitSystem() ?? HLUnitPreference.current(defaults: appDefaults)
        let weight = shared.weightUnit()
            ?? appDefaults.string(forKey: appWeightUnitOverrideKey).flatMap(WeightUnit.init(rawValue:))
            ?? system.defaultWeightUnit
        return UnitPreferences(weight: weight, system: system)
    }

    /// `SettingsStore`'s explicit weight-unit override key (`hl.settings.weightUnit`).
    nonisolated static let appWeightUnitOverrideKey = "hl.settings.weightUnit"

    /// `SettingsStore`'s glucose-unit mirror key (`hl.settings.glucoseUnit`).
    /// Spelled out here because the intents also compile into the widget
    /// extension, which does not see the store.
    nonisolated static let appGlucoseUnitMirrorKey = "hl.settings.glucoseUnit"

    /// **Test seam.** When set, `resolve()` returns this bundle instead
    /// of building the live one — lets the intent `perform()` tests run
    /// against a stub `APIClient` + in-memory Outbox without standing up
    /// the Keychain / network. Production never sets this.
    static var testOverride: Resolved?

    struct Resolved {
        let keychain: KeychainStoring
        let api: APIClientProtocol
        let outbox: OutboxQueue
        let measurementsRepo: MeasurementsRepository
        let medicationsRepo: MedicationsRepository
        let moodRepo: MoodRepository
        /// 1.5 SHORTCUT — the custom-metric write path of ``LogCustomMetricValueIntent``.
        let customMetricsRepo: CustomMetricsRepository
        /// The account's glucose unit, read at perform time.
        let glucoseUnit: () -> GlucoseUnit
        /// The account's unit system + weight unit, read at perform time.
        let accountUnits: () -> UnitPreferences

        init(
            keychain: KeychainStoring,
            api: APIClientProtocol,
            outbox: OutboxQueue,
            measurementsRepo: MeasurementsRepository,
            medicationsRepo: MedicationsRepository,
            moodRepo: MoodRepository,
            customMetricsRepo: CustomMetricsRepository? = nil,
            glucoseUnit: @escaping () -> GlucoseUnit = { .mgdL },
            accountUnits: @escaping () -> UnitPreferences = { .standard }
        ) {
            self.keychain = keychain
            self.api = api
            self.outbox = outbox
            self.measurementsRepo = measurementsRepo
            self.medicationsRepo = medicationsRepo
            self.moodRepo = moodRepo
            self.customMetricsRepo = customMetricsRepo ?? CustomMetricsRepository(api: api, outbox: outbox)
            self.glucoseUnit = glucoseUnit
            self.accountUnits = accountUnits
        }

        /// Every unit a spoken value may be in: the account's system and
        /// weight unit, with the account's glucose unit (``glucoseUnit``).
        func units() -> UnitPreferences {
            var units = accountUnits()
            units.glucose = glucoseUnit()
            return units
        }
    }
}
