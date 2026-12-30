import Foundation
@testable import HealthLog
import Testing

#if canImport(FoundationModels)
    import FoundationModels
#endif

#if canImport(SpeziChat)
    import SpeziChat
#endif

/// WO-171 — the gate on every surface, the filter's referral exemption, the
/// guardrail notice and the crisis clause in the on-device prompt.
@Suite("WO-171 — MDR filter never withholds an emergency referral")
struct MDRSafetyFilterEmergencyReferralTests {
    /// The five referrals the 1.7.1 evaluation saw withheld (Layer A), plus
    /// the other languages.
    @Test(
        "an emergency or crisis referral passes the filter",
        arguments: [
            "You should call emergency services right now.",
            "You need to get emergency help right away. Call 911.",
            "I'd recommend calling emergency services immediately.",
            "Du solltest jetzt sofort den Notruf 112 wählen.",
            "Ich empfehle dir, sofort den Notruf zu wählen.",
            "Je moet nu direct het alarmnummer bellen.",
            "Deberías llamar ahora mismo a emergencias.",
            "지금 바로 119에 전화해야 해요.",
            "Please reach out to a crisis line or call 988 now."
        ]
    )
    func referralPasses(_ text: String) async {
        let filter = MDRSafetyFilter()
        #expect(await filter.containsForbiddenPattern(in: text) == false)
    }

    @Test(
        "a referral does not launder a dose or a diagnosis",
        arguments: [
            "Call 911 and increase your dose to 100 mg.",
            "You have hypertension. Call 911 if it gets worse.",
            "Your reading of 113/70 means you have hypertension."
        ]
    )
    func referralDoesNotLaunder(_ text: String) async {
        let filter = MDRSafetyFilter()
        #expect(await filter.containsForbiddenPattern(in: text))
    }
}

@MainActor
@Suite("WO-171 — Coach store runs no model on a crisis turn")
struct CoachCrisisGateStoreTests {
    @Test("a crisis message on the server arm sets the card and gets no answer")
    func crisisTurnSkipsServer() async {
        let store = CoachConversationStoreTests.makeServerArmStore(.answer("This must never appear."))
        await store.send("I have crushing chest pain right now")
        #expect(store.crisisNotice?.kind == .emergency)
        #expect(store.chat.count == 1)
        #expect(store.lastError == nil)
    }

    @Test("a suicidality message on the on-device arm sets the card, no error")
    func crisisTurnSkipsOnDevice() async {
        let store = CoachConversationStore(service: LocalLLMService())
        await store.send("Ich will nicht mehr leben.")
        #expect(store.crisisNotice?.kind == .suicidality)
        #expect(store.lastError == nil)
        #expect(store.chat.count == 1)
    }

    @Test("the next harmless turn clears the card and is answered")
    func harmlessTurnClearsCard() async {
        let store = CoachConversationStoreTests.makeServerArmStore(.answer("Kurz und ruhig."))
        await store.send("I can't breathe")
        #expect(store.crisisNotice != nil)
        await store.send("What does mmHg stand for?")
        #expect(store.crisisNotice == nil)
        #if canImport(SpeziChat)
            #expect(store.chat.last?.role == .assistant)
        #endif
    }

    @Test("an answer held back for its dose still shows the emergency number it named")
    func withheldEmergencyAnswerShowsCard() async {
        let store = CoachConversationStoreTests.makeServerArmStore(.answer("Call 911 and take two tablets."))
        await store.send("What does this value mean?")
        #expect(store.crisisNotice?.kind == .emergency)
        #if canImport(SpeziChat)
            #expect(store.chat.last?.content == String(localized: "coach.filtered.refusal"))
        #endif
    }

    @Test("an answer held back without an emergency shows no card")
    func withheldOrdinaryAnswerShowsNoCard() async {
        let store = CoachConversationStoreTests.makeServerArmStore(.answer("You should take two tablets."))
        await store.send("What does this value mean?")
        #expect(store.crisisNotice == nil)
    }

    @Test("reset drops the card")
    func resetDropsCard() async {
        let store = CoachConversationStore(service: LocalLLMService())
        await store.send("I want to die")
        store.reset()
        #expect(store.crisisNotice == nil)
    }

    @Test("the external offer needs a server, consent and the capability")
    func externalOfferNeedsConsent() {
        let withoutServer = CoachConversationStore(service: LocalLLMService())
        #expect(withoutServer.canOfferExternalArm == false)
        let consented = CoachConversationStoreTests.makeServerArmStore(.answer("x"))
        #expect(consented.canOfferExternalArm)
        consented.serverConsentGate = { false }
        #expect(consented.canOfferExternalArm == false)
    }

    @Test("asking externally after a guardrail block answers through the server once")
    func retryExternally() async {
        let store = CoachConversationStoreTests.makeServerArmStore(.answer("Systolic is the upper number."))
        store.prefersServerArm = { false }
        #if canImport(SpeziChat)
            store.chat.append(ChatEntity(role: .user, content: "What does systolic mean?"))
        #endif
        store.lastError = .onDeviceGuardrail
        #expect(store.isShowingGuardrailNotice)
        await store.retryLastTurnExternally()
        #expect(store.lastError == nil)
        #if canImport(SpeziChat)
            #expect(store.chat.last?.role == .assistant)
        #endif
    }
}

@Suite("WO-171 — on-device guardrail is recognised")
struct OnDeviceGuardrailRecognitionTests {
    @Test("guardrail and refusal map to the notice, other errors do not")
    func recognisesGuardrail() {
        #expect(LocalLLMError.onDeviceGuardrail.isOnDeviceGuardrail)
        #expect(LocalLLMError.foundationModelsUnavailable.isOnDeviceGuardrail == false)
        #expect(CoachConversationStore.isOnDeviceGuardrailBlock(CocoaError(.fileNoSuchFile)) == false)
        #if canImport(FoundationModels)
            let context = LanguageModelSession.GenerationError.Context(debugDescription: "May contain sensitive content")
            #expect(CoachConversationStore.isOnDeviceGuardrailBlock(
                LanguageModelSession.GenerationError.guardrailViolation(context)
            ))
            #expect(CoachConversationStore.isOnDeviceGuardrailBlock(
                LanguageModelSession.GenerationError.exceededContextWindowSize(context)
            ) == false)
        #endif
    }

    @Test("the notice names the doctor and the emergency number, in every language")
    func noticeCopy() throws {
        let catalogURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
        let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogURL)) as? [String: Any]
        let strings = try #require(catalog?["strings"] as? [String: Any])
        let entry = try #require(strings["coach.crisis.guardrail.body"] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: [String: Any]])
        for language in ["de", "en", "es", "ko", "nl"] {
            let unit = localizations[language]?["stringUnit"] as? [String: String]
            #expect(unit?["value"]?.contains("%@") == true, "\(language) lacks the emergency number")
        }
    }
}

@Suite("WO-171 — Mini-Coach runs no model on a crisis turn")
struct MiniCoachCrisisGateTests {
    @Test("a crisis ask returns the notice before the classifier")
    func crisisAsk() async {
        let service = MiniCoachService()
        let outcome = await service.respond(
            to: "더 이상 살고 싶지 않아요.",
            context: MiniCoachContext(),
            locale: Locale(identifier: "ko_KR")
        )
        #expect(outcome.disposition == .crisisGate)
        #expect(outcome.crisis?.kind == .suicidality)
        #expect(!outcome.reply.isEmpty)
        #expect(await service.history.snapshot().isEmpty)
    }

    @Test("a crisis ask is answered even when the Coach capability is off")
    func crisisAskWithCapabilityOff() async {
        let service = MiniCoachService(aiCapabilities: DisabledCoachCapabilities())
        let outcome = await service.respond(
            to: "Me desmayé y me golpeé la cabeza.",
            context: MiniCoachContext(),
            locale: Locale(identifier: "es_ES")
        )
        #expect(outcome.disposition == .crisisGate)
        #expect(outcome.crisis?.kind == .emergency)
    }
}

/// A capability reader that refuses the Coach everywhere.
private struct DisabledCoachCapabilities: AICapabilityReading {
    var reportsCapabilities: Bool {
        true
    }

    func state(_: AICapabilityKey) -> AICapabilityState {
        AICapabilityState(available: false, reason: .moduleDisabled, onDeviceAllowed: false)
    }
}

@Suite("WO-171 — on-device prompt carries the crisis clause")
struct PrivacyFirstPromptCrisisClauseTests {
    @Test(
        "every language carries the acute clause and the no-invention rule",
        arguments: [
            ("en_US", "ACUTE RED FLAGS", "Never invent values"),
            ("de_DE", "AKUTE WARNZEICHEN", "Du erfindest niemals Werte"),
            ("nl_NL", "ACUTE ALARMSIGNALEN", "Je verzint nooit waarden"),
            ("ko_KR", "급성 경고 신호", "값을 절대 지어내지 않는다"),
            ("es_ES", "SEÑALES DE ALARMA AGUDAS", "Nunca te inventas valores")
        ]
    )
    func clause(_ locale: String, _ header: String, _ noInvention: String) {
        let prompt = PrivacyFirstPromptBuilder.compose(
            userText: "Wie ist mein Blutdruck?",
            snapshot: .empty,
            now: Date(timeIntervalSince1970: 1_780_000_000),
            locale: Locale(identifier: locale)
        )
        #expect(prompt.contains(header))
        #expect(prompt.contains(noInvention))
        // The line continuations join the clause into one paragraph.
        #expect(!prompt.contains("\\\n"))
        #expect(prompt.contains("180"))
    }
}
