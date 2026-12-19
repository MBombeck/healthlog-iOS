import Foundation
@testable import HealthLog
import Testing

/// WO-171 follow-up — the "On-device" assistant choice is retired for health
/// questions (``OnDeviceHealthText``). The test case is an EXISTING
/// installation: one that chose On-device (and the Mini-Coach) under 1.7.1 and
/// now starts this build. It must land on "No assistant" with the note, never
/// on a dead on-device Coach, an empty state or a crash.
@MainActor
@Suite("WO-171 — retiring the on-device assistant on an existing installation")
struct OnDeviceRetirementTests {
    private static func defaults(_ name: String = #function) -> UserDefaults {
        let suite = "wo171.retire.\(name).\(UUID().uuidString)"
        // swiftlint:disable:next force_unwrapping
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test("the switch is off in this build")
    func switchIsOff() {
        #expect(OnDeviceHealthText.isEnabled == false)
        #expect(AIConsentStore.miniCoachEnabledKey == MiniCoachDefaultsKeys.enabled)
    }

    @Test("an installation that chose On-device under 1.7.1 starts on No assistant, with the note")
    func existingOnDeviceInstallationFallsBack() {
        let defaults = Self.defaults()
        // The state 1.7.1 left behind after "On-device" and the Mini-Coach.
        defaults.set(true, forKey: AIConsentStore.onDeviceDefaultsKey)
        defaults.set(true, forKey: MiniCoachDefaultsKeys.enabled)
        defaults.set(true, forKey: MiniCoachDefaultsKeys.onboarded)

        let store = AIConsentStore(keychain: InMemoryKeychain(), defaults: defaults)

        #expect(store.aiMode == .none)
        #expect(store.isOnDeviceEnabled == false)
        #expect(defaults.bool(forKey: MiniCoachDefaultsKeys.enabled) == false)
        #expect(store.showsOnDeviceRetiredNotice)
        // The second launch changes nothing and keeps the note.
        let again = AIConsentStore(keychain: InMemoryKeychain(), defaults: defaults)
        #expect(again.aiMode == .none)
        #expect(again.showsOnDeviceRetiredNotice)
    }

    @Test("a fresh installation gets no note")
    func freshInstallationHasNoNote() {
        let store = AIConsentStore(keychain: InMemoryKeychain(), defaults: Self.defaults())
        #expect(store.aiMode == .none)
        #expect(store.showsOnDeviceRetiredNotice == false)
    }

    @Test("an installation on External AI is untouched and shows no note")
    func externalInstallationUntouched() {
        let defaults = Self.defaults()
        let keychain = InMemoryKeychain()
        let first = AIConsentStore(keychain: keychain, defaults: defaults)
        first.grant(for: .anthropic)
        let store = AIConsentStore(keychain: keychain, defaults: defaults)
        #expect(store.aiMode == .online)
        #expect(store.showsOnDeviceRetiredNotice == false)
    }

    @Test("choosing another assistant after the fallback hides the note")
    func choosingAnotherAssistantHidesNote() {
        let defaults = Self.defaults()
        defaults.set(true, forKey: AIConsentStore.onDeviceDefaultsKey)
        let store = AIConsentStore(keychain: InMemoryKeychain(), defaults: defaults)
        #expect(store.showsOnDeviceRetiredNotice)
        store.grant(for: .anthropic)
        #expect(store.aiMode == .online)
        #expect(store.showsOnDeviceRetiredNotice == false)
    }

    @Test("no caller can pick On-device again")
    func onDeviceCannotBePicked() {
        let store = AIConsentStore(keychain: InMemoryKeychain(), defaults: Self.defaults())
        let mode = store.setMode(.onDevice, activeProvider: .unconfigured, requestOnlineConsent: false)
        #expect(mode == .none)
        #expect(store.isOnDeviceEnabled == false)
        store.setOnDeviceEnabled(true)
        #expect(store.aiMode == .none)
    }

    @Test("the pickers no longer offer On-device")
    func pickersOfferNoOnDevice() {
        let settings = AISourceOptions.offered(onDeviceAvailability: .available).map(\.mode)
        #expect(!settings.contains(.onDevice))
        #expect(settings.contains(.none) && settings.contains(.online) && settings.contains(.byoKey))
        #expect(AISourceOptions.coachChoice(hasServerProvider: true).map(\.mode) == [.online])
    }

    @Test("the Coach runs no on-device turn")
    func coachRunsNoOnDeviceTurn() async {
        let store = CoachConversationStore(service: LocalLLMService())
        #expect(store.onDeviceArmAvailable == false)
        await store.send("What does mmHg stand for?")
        if case .foundationModelsUnavailable = store.lastError {} else {
            Issue.record("expected the unavailable state, got \(String(describing: store.lastError))")
        }
    }

    @Test("the Mini-Coach answers with the note, the crisis gate still answers")
    func miniCoachOff() async {
        let service = MiniCoachService()
        let plain = await service.respond(
            to: "Was ist mein letztes Gewicht?", context: MiniCoachContext(), locale: Locale(identifier: "de_DE")
        )
        // Refused by the classifier or stopped by the switch: never a model answer.
        #expect([.unsupported, .refusedByClassifier].contains(plain.disposition))
        #expect(!plain.reply.isEmpty)
        let crisis = await service.respond(to: "I want to die", context: MiniCoachContext(), locale: Locale(identifier: "en_US"))
        #expect(crisis.disposition == .crisisGate)
    }

    @Test("briefing, trend observations and reminder phrases take their deterministic path")
    func freeFormGeneratorsFallBack() async {
        let briefing = await OnDeviceBriefingService()
            .generate(measurements: [], healthScore: nil, locale: Locale(identifier: "de_DE"))
        #expect(briefing.fallbackReason == .retiredForHealthText)
        let trend = await TrendObservationsService()
            .observe(metric: .pulse, series: Self.pulseSeries(), locale: Locale(identifier: "de_DE"))
        #expect(trend.fallbackReason == TrendObservationOutcome.FallbackReason.retiredForHealthText)
        let reminder = await SmartReminderPhraseService().generate(context: Self.reminderContext())
        #expect(reminder.fallbackReason == .retiredForHealthText)
    }

    private static func pulseSeries() -> [HealthLog.Measurement] {
        (0 ..< 8).map { idx in
            HealthLog.Measurement(
                id: "m-\(idx)",
                kind: .pulse,
                recordedAt: Date().addingTimeInterval(TimeInterval(idx * 3600)),
                value: .scalar(70 + Double(idx % 3))
            )
        }
    }

    private static func reminderContext() -> ReminderPhraseContext {
        ReminderPhraseContext(medicationName: "Lisinopril", slot: .morning)
    }
}
