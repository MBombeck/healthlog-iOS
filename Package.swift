// swift-tools-version: 6.0
//
// SPM-Manifest fuer die plattform-unabhaengigen Anteile von HealthLog
// (Models, Services-Core, Repositories, Cache, Sync, Pharmacokinetics, Util).
// Production-Build geht ueber das `xcodegen`-erzeugte `.xcodeproj`; dieser
// Manifest existiert, damit `swift build` / `swift test` die Modulgrenze
// "HealthLogCore kompiliert iOS-frei (kein UIKit/HealthKit/Spezi/FHIR)"
// als CI-Gate erzwingen koennen.
//
// Wichtig: der `HealthLogCore`-Target nutzt eine **explizite `sources:`-
// Allowlist** statt einer `exclude:`-Denylist. Grund: der gemeinsame
// `HealthLog/`-Pfad enthaelt auch app-/iOS-only Code (Screens, Stores,
// DesignSystem-Components, FHIR/ModelsR4, HealthKit-/Spezi-Services,
// FoundationModels `@Generable`, AppIntents, Vision, PDF). Eine Denylist
// liesse jeden neu hinzugefuegten app-only File still in den Core-Target
// lecken und damit die Modulreinheit unbemerkt brechen. Die Allowlist
// dokumentiert positiv, was "Core" ist, und faengt Leaks beim naechsten
// `swift build` ab.
import PackageDescription

/// #354 — the suites that run against `HealthLogCore` on the Mac: arithmetic
/// and decoding, no app bundle (translations), no keychain item, no URLProtocol
/// stub. Everything else under `HealthLogTests/` needs the app target and runs in
/// the simulator. A list rather than the whole folder, so a new app suite never
/// breaks `swift build --build-tests`. Add a suite here when it only touches Core
/// (`#if SWIFT_PACKAGE`, `@testable import HealthLogCore`).
///
/// The Android port cuts the target's source list out of this file with sed, from
/// its opening bracket to the closing one. Keep that literal in the target and
/// this list up here, or the port reads test files as Core sources.
let coreTestSources: [String] = [
    "Core/AIInsightResponseDecodingTests.swift",
    "Core/APIClientSecurityFixesTests.swift",
    "Core/BatchSyncThrottleTests.swift",
    "Core/CertificatePinnerTests.swift",
    "Core/ComprehensiveDigestDecodingTests.swift",
    "Core/ComprehensiveDigestToleranceTests.swift",
    "Core/CycleEngineServerConstantsTests.swift",
    "Core/CycleGateResolverTests.swift",
    "Core/CyclePredictionEngineTests.swift",
    "Core/DashboardScoreRingsDecodingTests.swift",
    "Core/DashboardSnapshotBriefingDecodingTests.swift",
    "Core/GlucoseUnitGuardTests.swift",
    "Core/HLErrorTests.swift",
    "Core/HealthKitBackfillWindowTests.swift",
    "Core/HealthKitBatchDTOTests.swift",
    "Core/HealthKitSyncDecodingTests.swift",
    "Core/HealthScoreDecodingTests.swift",
    "Core/InsightProviderTests.swift",
    "Core/JSONDecoderHLDefaultTests.swift",
    "Core/KeychainStoreTests.swift",
    "Core/LTTBTests.swift",
    "Core/LogSanitizerTests.swift",
    "Core/MeasurementBatchAcceptanceTests.swift",
    "Core/MeasurementBatchUploaderBackoffTests.swift",
    "Core/MeasurementBatchUploaderSlowServerTests.swift",
    "Core/MeasurementBatchUploaderTests.swift",
    "Core/MeasurementCodingTests.swift",
    "Core/MeasurementListWireResponseTolerantTests.swift",
    "Core/MeasurementTypeCAT1Tests.swift",
    "Core/MeasurementTypeV125Tests.swift",
    "Core/MedicationIntakeWireTests.swift",
    "Core/MedicationRecurrenceCalendarDayTests.swift",
    "Core/MedicationRecurrenceEngineTests.swift",
    "Core/MedicationScheduleCadenceTests.swift",
    "Core/MedicationWireTests.swift",
    "Core/MetricStatusDTODecodingTests.swift",
    "Core/MoodCustomTagLabelTests.swift",
    "Core/RefreshCoordinatorGraceTests.swift",
    "Core/RefreshOutcomeTests.swift",
    "Core/SeriesDownsamplerTests.swift",
    "Core/ServerAccessHeadersTests.swift",
    "Daily/DailyDigestSignalLineTests.swift",
    "Mocks/InMemoryKeychain.swift",
    "Models/AuthNotificationPrefsPayloadTests.swift",
    "Models/ComplianceDayRateTests.swift",
    "Models/CustomMetricCorrelationTests.swift",
    "Models/DashboardWidgetLayoutTests.swift",
    "Models/HeroRingOrderTests.swift",
    "Models/InjectionSiteTrackingTests.swift",
    "Models/InsightsLayoutSectionsTests.swift",
    "Models/MedicationNextDoseTests.swift",
    "Models/ReadingOriginTests.swift",
    "Models/ServerHealthMeasurementTypesM11Tests.swift",
    "Models/UnknownIntakeStatusToleranceTests.swift",
    "Repositories/GlucoseContextRoundTripTests.swift",
    "Repositories/OptimisticWriteTokenTests.swift",
    "Screens/ChartAXCoverageTests.swift",
    "Server151/TodayTimeOfDayTests.swift",
    "Services/AIConsentGrantRoundTripTests.swift",
    "Services/AIConsentStoreObservationTests.swift",
    "Services/AIConsentStoreTests.swift",
    "Services/PDF/DoctorReportChartRendererTests.swift",
    "Stores/CoachFocusFilterSuppressionTests.swift",
    "Stores/MeasurementBatchUploaderNotifierTests.swift",
    "Support/AICapabilityTestSupport.swift"
]

let package = Package(
    name: "HealthLogCore",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [
        .library(name: "HealthLogCore", targets: ["HealthLogCore"])
    ],
    targets: [
        .target(
            name: "HealthLogCore",
            path: "HealthLog",
            // `CoachInsight` nutzt `@Generable` (FoundationModels, nur
            // macOS 26 / iOS 26) — gehoert in den App-Target, nicht in Core.
            exclude: [
                "Models/CoachInsight.swift",
                // Mirror der HealthLogWidgets-Repositories-Excludes
                // (project.yml): dieses Repo referenziert einen app-only
                // Model-Typ, der in einer Screen-Datei definiert ist
                // (`PasskeyEntry`), also NICHT plattform-frei. Der `sources:`
                // globt `Repositories/`; ohne diese Excludes leaken die
                // app-only Typen in Core und `swift build` bricht (H1). Note:
                // `AuditLogRepository.swift` kompiliert plattform-frei und
                // bleibt daher in Core (bewusst nicht mit-excludiert).
                "Repositories/PasskeyRepository.swift",
                // 09-15 — `HealthLog/Resources/` is the APP target's resource
                // bundle (`Assets.xcassets`, `Localizable.xcstrings`, the
                // xcodegen-generated `Info.plist`/entitlements and the
                // `de.lproj`/`en.lproj` `InfoPlist.strings` pair). None of it
                // belongs to `HealthLogCore`, which is a compile-only module
                // gate that never loads a bundle. SwiftPM scans the whole
                // target `path:` for RESOURCES independently of the `sources:`
                // allowlist, so the two `.lproj` directories made the target
                // "localized" and SwiftPM hard-errored with `manifest property
                // 'defaultLocalization' not set` — which is what took CI's
                // `swift build` step red from `a617af3f` onwards while the
                // Xcode build stayed green. Excluding the directory is the fix
                // rather than declaring `defaultLocalization:`, because the
                // core module must process NO resources at all: declaring a
                // default localization would make SwiftPM build a resource
                // bundle for a module that never reads one, and would silently
                // absorb every future app resource into the core target — the
                // exact leak the `sources:` allowlist exists to prevent.
                "Resources"
            ],
            sources: [
                // Reine Value-Types / Models (Codable, Sendable). Eine
                // Handvoll (`MetricKindDescriptor`, `PersonalRecord`,
                // `MetricSeriesProjection`) referenziert DesignSystem-Tints
                // (HLText/HLSurface/HLChartTints) — die liegen in der
                // plattform-freien `DesignSystem/Tokens.swift` (nur SwiftUI),
                // die unten explizit mit aufgenommen wird.
                "Models",
                // APIClient, Keychain, Logger, Reachability, IdempotencyKey,
                // CertificatePinner, AuthService, FeatureFlags, … — alles
                // plattform-frei. HealthKit-/Notification-/Passkey-/Spezi-
                // Services sind bewusst NICHT gelistet (iOS-only).
                "Services/AIConsentStore.swift",
                // WO-171 — the store retires a stored on-device choice in its
                // init; both files are Foundation-only.
                "Services/AIConsentStore+OnDeviceRetirement.swift",
                "Services/AI/OnDeviceHealthText.swift",
                // v0.13 BYO — `AIConsentStore`/`AuthService` referenzieren
                // `BYOProviderID` (Consent-Namespace) + `BYOKeyStore.wipeAll()`
                // (Account-Delete-Pfad) + dessen Typed-Error. Alle drei sind
                // Foundation-only (KeychainStoring), gehoeren also in Core.
                // Adapter + BYOLLMService (URLSession) bleiben app-only.
                "Services/AI/BYO/BYOProviderID.swift",
                "Services/AI/BYO/BYOKeyStore.swift",
                "Services/AI/BYO/BYOLLMError.swift",
                "Services/APIClient.swift",
                // Phase 09 / plan 09-02 — APIClient's conformance to the
                // file-backed upload requirement; without it Core would
                // fall back to the protocol's throwing default.
                "Services/APIClient+FileUpload.swift",
                "Services/APIClient+CredentialHost.swift",
                "Services/CredentialHostBinding.swift",
                // D5 #2 — the shared `/api/auth/me` snapshot `send` reads through.
                "Services/APIClient+AuthMeSnapshot.swift",
                "Services/APIClient+MfaEnrollmentHold.swift",
                // B5 (1.4) — which 401s surface instead of signing out.
                "Services/APIClient+CredentialCheck.swift",
                "Services/APIClient+HealthProbe.swift",
                "Services/APIClient+Pinning.swift",
                "Services/APIClient+ServerVersion.swift",
                "Services/APIClient+IssuesRefusal.swift",
                "Services/APIClient+ModuleRoutes.swift",
                "Services/ModuleRouteGate.swift",
                // Phase 09 / plan 09-02 — `APIClientProtocol` names the
                // file-backed upload request, so Core must compile it too.
                "Services/APIFileUploadRequest.swift",
                "Services/APIRequest.swift",
                "Services/AuthService.swift",
                // 09-15 — `AuthService` names these wire DTOs in twelve of its
                // own signatures (`NativeLoginResponse`,
                // `MfaWebauthnOptionsResponse`, `PasskeyLoginOptionsResponse`,
                // `WebAuthnAssertionDTO`) and returns `OidcStatus` from
                // `oidcStatus()`. Both files are `import Foundation` only. They
                // were missing from the allowlist and NOBODY noticed, because
                // the manifest error above aborted `swift build` before a
                // single file was compiled — the module-purity gate had never
                // actually run.
                "Services/AuthService+WireDTOs.swift",
                // R2 / #115 A6 — the refresh's device-id read lives beside
                // `AuthService.refresh()`; Foundation only.
                "Services/AuthService+RefreshDeviceID.swift",
                // 1.5 KONTO — the account deletion path, moved out of
                // `AuthService.swift`; Foundation only.
                "Services/AuthService+Account.swift",
                // D3 #2: sign-out deletes the device's own row first; called
                // from `AuthService.swift`; Foundation only.
                "Services/AuthService+DeviceRow.swift",
                // BUGHUNT-3 F1: the registration status probe and the register
                // body (setup token); Foundation only.
                "Services/AuthService+Registration.swift",
                "Services/OidcStatus.swift",
                // 09-15 — `EcgRepository` and `WorkoutsRepository` (both in the
                // wholesale-globbed `Repositories/`) build their routes from
                // `HealthIngestRoute`, which imports nothing at all.
                "Services/HealthIngestRoute.swift",
                "Services/AvatarCache.swift",
                "Services/BatchSyncThrottle.swift",
                "Services/BiometricGate.swift",
                "Services/CertificatePinner.swift",
                // W-COACH-SSE — APIClient references CoachStreamTimeoutPolicy
                // (coach SSE streaming-session timeout values); Foundation-only
                // value type, must compile into Core alongside APIClient.swift.
                "Services/CoachStreamTimeoutPolicy.swift",
                "Services/DoctorReportService.swift",
                "Services/DoctorReportTmpSweeper.swift",
                "Services/IdempotencyKey.swift",
                "Services/KeychainStore.swift",
                // #115 / 0.3 — the per-account partition token the refusal
                // register (`Repositories/HealthRefusalRegister.swift`) keys on.
                // Foundation only; its own doc already places it in Core.
                "Services/HealthKitBackfillWindowStore.swift",
                "Services/Logger.swift",
                // Audit-M2 — non-trapping in-memory floor der SwiftData-Recovery-
                // Ladders (`OutboxQueue+WriteAhead`, `SWRCacheFactory`, beide in
                // Core). Foundation + SwiftData only, plattform-frei.
                "Services/ModelContainerRecovery.swift",
                "Services/PasskeyProtocol.swift",
                "Services/Reachability.swift",
                "Services/RefreshCoordinator.swift",
                "Services/RefreshOutcome.swift",
                "Services/ServerReachabilityProbe.swift",
                // 13-02 — `AuthService.webLoginAvailable()` stopped being a
                // version statement and now asks the login route where it
                // leads. The probe (and the shared route builder the browser
                // leg forwards to) lives here; the throwaway S256 challenge it
                // sends comes from `OidcPKCE`, a CryptoKit+Foundation value
                // type that was app-only only because nothing in Core had
                // needed it yet.
                "Services/WebLoginRouteProbe.swift",
                "Services/OidcPKCE.swift",
                // SWR + Outbox repositories — plattform-frei.
                "Repositories",
                // #191 — the medication capability flags `ServerFeatures`
                // decodes; Foundation-only, shared with the extensions.
                "WidgetShared/MedicationServerContract.swift",
                // F2: the repository notes own takes in the resolved-dose ledger.
                "WidgetShared/ResolvedDoseLedger.swift",
                "WidgetShared/ResolvedDose.swift",
                // The slot of a dose and the moment it rings; the reminder plan
                // in `Models` and the ledger read it.
                "WidgetShared/MedicationReminderClock.swift",
                "WidgetShared/WidgetAppGroup.swift",
                // SwiftData/Keychain caches — plattform-frei.
                "Cache",
                "Sync",
                "Pharmacokinetics",
                "Util",
                // Nur die Token-Dateien aus DesignSystem (reine SwiftUI-Farb-/
                // Spacing-/Motion-Tokens). Die DesignSystem-*Components*
                // (HLCard, HLButton, … = UIKit-guarded UI) bleiben App-only.
                // W-B188 splittete `Tokens.swift` in thematische Geschwister
                // (file-length). Die Core-Models (`MetricKindDescriptor`,
                // `PersonalRecord`, …) referenzieren `HLSurface`/`HLText`/
                // `HLAccent` aus diesen Splits — ohne sie bricht `swift build`
                // (H1). Mirror des Widget-Allowlists (project.yml).
                "DesignSystem/Tokens.swift",
                "DesignSystem/Tokens+Layout.swift",
                "DesignSystem/Tokens+Motion.swift",
                "DesignSystem/Tokens+Charts.swift",
                "DesignSystem/Tokens+Surfaces.swift",
                // 09-15 — `Tokens+Tint.swift` was deleted by `6eae69dc`
                // ("monochrome — remove preferredTint accent + HLTint enum")
                // and `HLAccent` now lives in `Tokens+Surfaces.swift`, already
                // listed above. The stale entry produced only
                // `warning: Invalid Source '…/Tokens+Tint.swift': File not
                // found.` — a warning `swift build` does not fail on, which is
                // why an allowlist entry pointing at nothing survived. The
                // 09-15 SPM gate fails closed on that warning from now on.
                "DesignSystem/Tokens+Shadow.swift"
            ]
        ),
        .testTarget(
            name: "HealthLogCoreTests",
            dependencies: ["HealthLogCore"],
            path: "HealthLogTests",
            sources: coreTestSources
        )
    ]
)
