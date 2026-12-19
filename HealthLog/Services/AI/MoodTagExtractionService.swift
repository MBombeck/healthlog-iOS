import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Result of an on-device mood-tag extraction attempt.
///
/// `nil` `suggestions` is the contract callers (`MoodStore.suggestTags`,
/// `EditMoodSheet`) inspect for fallback routing: any of {device-ineligible,
/// capability-not-allowed, safety-refused, framework-unavailable, generation-failed,
/// empty-input} maps to `nil` so the caller can present a calm, neutral
/// empty-state to the user. We deliberately do not synthesise local tags as
/// a heuristic — mood-tag extraction is semantic, not lexical, and a regex
/// fallback would shadow-implement diagnostic copy (R4 §5 MDR posture).
public struct MoodTagSuggestionOutcome: Sendable {
    public let suggestions: [MoodTagSuggestion]?
    public let fallbackReason: FallbackReason?

    public enum FallbackReason: String, Sendable {
        case deviceIneligible
        case appleIntelligenceDisabled
        case modelNotReady
        case capabilityNotAllowed
        case safetyRefused
        case generationFailed
        case frameworkUnavailable
        /// ``OnDeviceLanguageGate`` is closed for the interface language:
        /// the model or the MDR filter does not speak it. Never answered in
        /// another language instead.
        case languageUnsupported
        /// Note input was empty / whitespace-only — there is nothing to
        /// extract from. Caller suppresses the suggestion-row entirely.
        case emptyInput
    }

    public static func success(_ suggestions: [MoodTagSuggestion]) -> Self {
        .init(suggestions: suggestions, fallbackReason: nil)
    }

    public static func fallback(_ reason: FallbackReason) -> Self {
        .init(suggestions: nil, fallbackReason: reason)
    }
}

/// A single tag suggestion extracted from a free-text mood note.
///
/// **MDR posture (per R4 §5):** suggestions are SUGGESTIONS, not facts.
/// The struct deliberately carries no severity, no diagnostic mapping, no
/// causal claim — just a human-legible label the user can tap-to-accept.
/// The text label is consumed verbatim by the user-visible suggestion row;
/// nothing else mutates it before render, so the safety filter scrubbing
/// guarantee holds from extraction site to user surface.
public struct MoodTagSuggestion: Sendable, Equatable, Hashable, Identifiable {
    public let label: String
    public var id: String {
        label
    }

    public init(label: String) {
        self.label = label
    }
}

/// On-device mood-tag extraction. Wraps Apple FoundationModels'
/// `LanguageModelSession` to convert a free-text mood note into a small set
/// of structured tag suggestions. All model output is passed through
/// `MDRSafetyFilter` before reaching the caller — if any field trips the
/// 15-pattern matrix (predictive, prescriptive, diagnostic, causal,
/// drug-level), the outcome is `.fallback(.safetyRefused)`.
///
/// **MDR posture:** the service returns SUGGESTIONS only. The caller MUST
/// surface them in a user-confirmation UI (tap-to-accept). The service
/// itself never persists, never auto-applies, never speaks in clinical
/// terms — it stays at a lexical extraction layer (R4 §5 extended).
///
/// **Availability:** callers don't need availability guards. The path that
/// actually invokes FoundationModels sits behind `#if canImport(FoundationModels)`
/// and checks `SystemLanguageModel.default.availability`. On
/// non-Apple-Intelligence devices the outcome maps to
/// `.fallback(.deviceIneligible)`. The caller hides the "Tags vorschlagen"
/// affordance entirely on unsupported devices.
///
/// **Feature flag:** gated behind `.assistantTrend` (per the D-2 dispatch
/// brief — re-uses the same operator-flag that governs trend observations
/// since both surfaces are derivations over per-day data).
public actor MoodTagExtractionService {
    /// The server-resolved AI capabilities (`/api/auth/me` `ai`).
    /// This service runs only while `.statusText` allows on-device work
    /// (`onDeviceAllowed`). The default is the legacy (pre-v1.39) reading; it
    /// never consults anything a previous build persisted.
    public let aiCapabilities: any AICapabilityReading
    public let safetyFilter: MDRSafetyFilter

    /// Hard cap on suggestion count. The user surface lists chips in a
    /// horizontal scroll row, so we keep the visible set short to avoid
    /// pagination + decision fatigue. Five is plenty — the v0.5.0 redesign
    /// uses six default + N custom tags and the user rarely picks more
    /// than 3.
    public static let maxSuggestions = 5

    /// Hard cap on per-tag label length (chars). Anything longer is almost
    /// certainly hallucinated free-text, not a tag label.
    public static let maxLabelLength = 32

    public init(
        aiCapabilities: any AICapabilityReading = LegacyAICapabilities(),
        safetyFilter: MDRSafetyFilter = MDRSafetyFilter()
    ) {
        self.aiCapabilities = aiCapabilities
        self.safetyFilter = safetyFilter
    }

    /// Extracts up to `Self.maxSuggestions` tag suggestions from the given
    /// note. Empty / whitespace input short-circuits to `.fallback(.emptyInput)`
    /// — the caller hides the "Tags vorschlagen" affordance.
    ///
    /// On the happy path, returns `.success(suggestions)` where each label
    /// is short, lower-case, MDR-scrubbed. The caller renders them as
    /// tap-to-accept chips; only after the user taps does a label become a
    /// real `MoodEntry.tags` entry.
    public func suggestTags(
        forNote rawNote: String,
        existingTags: [String] = [],
        locale: Locale = AppLanguage.current.locale
    ) async -> MoodTagSuggestionOutcome {
        let trimmed = rawNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .fallback(.emptyInput)
        }

        guard aiCapabilities.allowsOnDevice(.statusText) else {
            HLLog.api.info("MoodTagExtractionService: capability statusText does not allow on-device")
            return .fallback(.capabilityNotAllowed)
        }

        #if canImport(FoundationModels)
            return await extractUsingFoundationModels(
                rawNote: trimmed,
                existingTags: existingTags,
                locale: locale
            )
        #else
            return .fallback(.frameworkUnavailable)
        #endif
    }

    #if canImport(FoundationModels)
        private func extractUsingFoundationModels(
            rawNote: String,
            existingTags: [String],
            locale: Locale
        ) async -> MoodTagSuggestionOutcome {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                break
            case let .unavailable(reason):
                return .fallback(mapAvailabilityReason(reason))
            @unknown default:
                return .fallback(.deviceIneligible)
            }
            guard OnDeviceLanguageGate.allows(locale: locale) else {
                return .fallback(.languageUnsupported)
            }

            let prompt = MoodTagExtractionPrompt.build(rawNote: rawNote, existingTags: existingTags, locale: locale)
            let instructions = MoodTagExtractionPrompt.instructions(locale: locale)

            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(
                    to: prompt,
                    generating: GenerableMoodTagsExtraction.self,
                    options: GenerationOptions(temperature: 0.3)
                )
                let extraction = response.content.toExtraction()

                // MDR safety pass — bail if any label looks like advice / a
                // diagnostic claim / a prescriptive verb. The model is
                // instructed to stay neutral (short lexical labels only)
                // but the filter is the belt-and-braces guarantee.
                let scrubResult = await safetyFilter.scrub(extraction)
                switch scrubResult {
                case .passed:
                    let cleaned = Self.sanitise(extraction.suggestions, existingTags: existingTags)
                    return .success(cleaned)
                case .refused:
                    HLLog.api.error("MoodTagExtractionService: safety filter refused output")
                    return .fallback(.safetyRefused)
                }
            } catch {
                HLLog.api.error(
                    "MoodTagExtractionService: generation failed (\(String(describing: type(of: error)), privacy: .public))"
                )
                return .fallback(.generationFailed)
            }
        }

        private func mapAvailabilityReason(_ reason: SystemLanguageModel.Availability.UnavailableReason)
            -> MoodTagSuggestionOutcome.FallbackReason
        {
            switch reason {
            case .deviceNotEligible:
                return .deviceIneligible
            case .appleIntelligenceNotEnabled:
                return .appleIntelligenceDisabled
            case .modelNotReady:
                return .modelNotReady
            @unknown default:
                return .deviceIneligible
            }
        }
    #endif

    /// Post-process model output: trim, de-duplicate (case-insensitive),
    /// drop empties, drop labels already on the entry, cap length + count.
    /// Lives at type-scope so callers + tests can reuse it without an
    /// instance hop.
    static func sanitise(_ rawLabels: [String], existingTags: [String]) -> [MoodTagSuggestion] {
        let existingLower = Set(existingTags.map { $0.lowercased() })
        var seen: Set<String> = []
        var out: [MoodTagSuggestion] = []
        for raw in rawLabels {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let capped = trimmed.count > maxLabelLength ? String(trimmed.prefix(maxLabelLength)) : trimmed
            let key = capped.lowercased()
            guard !existingLower.contains(key) else { continue }
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(MoodTagSuggestion(label: capped))
            if out.count == maxSuggestions { break }
        }
        return out
    }
}

/// Transport-shell for the FM extraction result, kept iOS-18-compatible so
/// it can also serve as the input to `MDRSafetyFilter.scrub(_:)` without a
/// canImport gate. Mirrors the `OnDeviceBriefing` / `TrendObservation`
/// pattern — POD here, `@Generable` mirror lives in the service.
public struct MoodTagsExtraction: Sendable, Equatable, BriefingTextProvider {
    public var suggestions: [String]

    public init(suggestions: [String]) {
        self.suggestions = suggestions
    }

    public var allTextFields: [String] {
        suggestions
    }
}

#if canImport(FoundationModels)
    /// `@Generable` mirror of `MoodTagsExtraction`. Lives behind the
    /// `canImport(FoundationModels)` gate because Apple's macro requires
    /// the framework. Converted to the always-available POD shell via `toExtraction()`.
    ///
    /// The labels become the user's own free-text tags verbatim
    /// (`MoodFreeTextTagRules.insert`), with no canonical-key mapping, so they
    /// are written in the interface language the instructions name. The
    /// `@Guide` description is language-neutral English for that reason: it
    /// is baked in at compile time and its old German examples pulled a Dutch
    /// session's labels into German.
    @Generable
    struct GenerableMoodTagsExtraction {
        @Guide(
            description: "Up to 5 short tag labels (1-2 words, never a sentence) that name the topics of the note, " +
                "in the language the instructions require. " +
                "No diagnoses, no judgements, no recommendations. " +
                "Examples: 'sleep', 'stress', 'work', 'exercise'."
        )
        var suggestions: [String]

        func toExtraction() -> MoodTagsExtraction {
            MoodTagsExtraction(suggestions: suggestions)
        }
    }
#endif

/// Locale-aware prompt + instructions builder. The MDR safety contract is
/// baked into the system prompt — the model is told repeatedly to stay
/// lexical, never diagnostic, never predictive. The `MDRSafetyFilter` post-
/// pass is the belt-and-braces guarantee if the model drifts anyway.
enum MoodTagExtractionPrompt {
    static func build(rawNote: String, existingTags: [String], locale: Locale) -> String {
        let language = AppLanguage.resolve(locale)
        let existingClause: String
        if existingTags.isEmpty {
            existingClause = ""
        } else {
            let joined = existingTags.joined(separator: ", ")
            existingClause = language.pick(
                de: "\n\nBereits gesetzte Tags (NICHT wiederholen): \(joined)",
                en: "\n\nTags already on the entry (do NOT repeat): \(joined)",
                nl: "\n\nTags die al bij de registratie staan (NIET herhalen): \(joined)",
                ko: "\n\n이 기록에 이미 붙은 태그(반복하지 마라): \(joined)",
                es: "\n\nEtiquetas que ya tiene el registro (NO repetir): \(joined)",
                ru: "\n\nТеги, которые уже стоят у записи (НЕ повторять): \(joined)"
            )
        }
        switch language {
        case .nl:
            return """
            Vrije notitie van een gebruiker van een stemmingsdagboek:
            \"\"\"
            \(rawNote)
            \"\"\"\(existingClause)

            Haal maximaal 5 korte tag-labels (elk 1-2 woorden, geen zinnen) uit de notitie die de \
            onderwerpen beschrijven waarover de gebruiker schreef. \
            Gebruik alleen neutrale, beschrijvende labels in het Nederlands. \
            Stel GEEN diagnose. Raad NIETS aan. Voorspel NIETS. \
            Als er niets zuiver uit te halen is, geef dan een lege lijst terug.
            """
        case .en, .zhHans:
            return """
            Free-text mood note from a German/English health-journal user:
            \"\"\"
            \(rawNote)
            \"\"\"\(existingClause)

            Extract up to 5 short tag labels (1-2 words each, no sentences) that capture the topics the user wrote about. \
            Use neutral, descriptive labels only. \
            Do NOT diagnose anything. Do NOT recommend anything. Do NOT predict anything. \
            If nothing extracts cleanly, return an empty list.
            """
        case .de:
            return """
            Freitext-Notiz eines deutschen Stimmungs-Tagebuch-Nutzers:
            \"\"\"
            \(rawNote)
            \"\"\"\(existingClause)

            Extrahiere bis zu 5 kurze Tag-Labels (je 1-2 Wörter, keine Sätze), die die in der Notiz \
            angesprochenen Themen beschreiben. \
            Verwende nur neutrale, beschreibende Labels. \
            Diagnostiziere NICHTS. Empfehle NICHTS. Sage NICHTS vorher. \
            Wenn nichts sauber extrahierbar ist, gib eine leere Liste zurück.
            """
        case .ko:
            return koreanPrompt(rawNote: rawNote, existingClause: existingClause)
        case .es:
            return spanishPrompt(rawNote: rawNote, existingClause: existingClause)
        case .ru:
            return russianPrompt(rawNote: rawNote, existingClause: existingClause)
        }
    }

    /// The Russian user turn, outside `build` to keep that body under the
    /// function-length limit.
    private static func russianPrompt(rawNote: String, existingClause: String) -> String {
        """
        Свободная заметка человека, который ведёт дневник настроения:
        \"\"\"
        \(rawNote)
        \"\"\"\(existingClause)

        Извлеки до 5 коротких тегов (по 1-2 слова, без предложений), которые называют темы, \
        о которых человек написал. \
        Используй только нейтральные описательные теги по-русски. \
        НЕ ставь диагноз. НИЧЕГО не рекомендуй. НИЧЕГО не предсказывай. \
        Если извлечь ничего нельзя, верни пустой список.
        """
    }

    /// The Spanish user turn, outside `build` to keep that body under the
    /// function-length limit.
    private static func spanishPrompt(rawNote: String, existingClause: String) -> String {
        """
        Nota libre de una persona que usa un diario de estado de ánimo:
        \"\"\"
        \(rawNote)
        \"\"\"\(existingClause)

        Extrae hasta 5 etiquetas breves (de 1-2 palabras cada una, sin frases) que nombren los \
        temas sobre los que escribió la persona. \
        Usa solo etiquetas neutras y descriptivas en español. \
        NO des ningún diagnóstico. NO recomiendes nada. NO hagas predicciones. \
        Si no hay nada que extraer con claridad, devuelve una lista vacía.
        """
    }

    /// The Korean user turn, outside `build` to keep that body under the
    /// function-length limit.
    private static func koreanPrompt(rawNote: String, existingClause: String) -> String {
        """
        기분 기록 사용자가 자유롭게 쓴 메모:
        \"\"\"
        \(rawNote)
        \"\"\"\(existingClause)

        메모에서 사용자가 다룬 주제를 나타내는 짧은 태그를 최대 5개 뽑아라(각 1-2단어, 문장 금지). \
        중립적이고 묘사적인 한국어 태그만 쓴다. \
        아무것도 진단하지 마라. 아무것도 권하지 마라. 아무것도 예측하지 마라. \
        깔끔하게 뽑을 것이 없으면 빈 목록을 돌려준다.
        """
    }

    /// The system-instruction text for one interface language. Outside the
    /// `FoundationModels` gate so tests can pin every language's guardrails.
    ///
    /// Each block names its output language: the labels are stored verbatim
    /// as the user's free-text tags, so they must read in the interface
    /// language rather than as canonical keys.
    static func instructionText(for language: AppLanguage) -> String {
        language.pick(
            de: germanInstructions,
            en: englishInstructions,
            nl: dutchInstructions,
            ko: koreanInstructions,
            es: spanishInstructions,
            ru: russianInstructions
        )
    }

    #if canImport(FoundationModels)
        static func instructions(locale: Locale) -> Instructions {
            let text = instructionText(for: AppLanguage.resolve(locale))
            return Instructions {
                text
            }
        }
    #endif

    private static let englishInstructions = """
    You are a lexical-extraction tool for a German/English mood-journal app. \
    Your only job is to extract short tag labels from a free-text mood note. \
    Always write the labels in English.

    NON-NEGOTIABLE:
    - Output only short labels (1-2 words each, never sentences).
    - Never diagnose, predict, or prescribe.
    - Never reference a condition, disease, or symptom by clinical name.
    - Never recommend an action.
    - Never imply causality between metrics.
    - If nothing extracts cleanly, return an empty list — do NOT invent labels.

    STYLE: lexical, not advisory. You are a topic-extractor, not a doctor.
    """

    /// The second rule used to read "Diagnostiziere, sage nichts vorher,
    /// verordne nichts", which tells the model to diagnose; it now forbids it
    /// like the English and Dutch rows.
    private static let germanInstructions = """
    Du bist ein lexikalisches Extraktions-Werkzeug für eine deutsche Stimmungs-Tagebuch-App. \
    Deine einzige Aufgabe: kurze Tag-Labels aus einer Freitext-Stimmungsnotiz extrahieren. \
    Schreibe die Labels IMMER auf Deutsch.

    UNVERHANDELBAR:
    - Gib nur kurze Labels aus (je 1-2 Wörter, niemals Sätze).
    - Diagnostiziere nichts, sage nichts vorher, verordne nichts.
    - Erwähne keine Krankheit, kein Symptom und keine Indikation mit klinischem Namen.
    - Empfehle keine Handlung.
    - Behaupte keine kausalen Zusammenhänge zwischen Werten.
    - Wenn nichts sauber extrahierbar ist, gib eine leere Liste zurück — erfinde KEINE Labels.

    STIL: lexikalisch, nicht beratend. Du bist ein Themen-Extraktor, kein Arzt.
    """

    private static let dutchInstructions = """
    Je bent een lexicaal extractiehulpmiddel voor een stemmingsdagboek-app. \
    Je enige taak: korte tag-labels halen uit een vrije stemmingsnotitie. \
    Schrijf de labels ALTIJD in het Nederlands.

    NIET ONDERHANDELBAAR:
    - Geef alleen korte labels (elk 1-2 woorden, nooit zinnen).
    - Stel nooit een diagnose, voorspel niets en schrijf niets voor.
    - Noem geen aandoening, ziekte, symptoom of indicatie bij een klinische naam.
    - Raad geen handeling aan.
    - Beweer geen oorzakelijke verbanden tussen waarden.
    - Als er niets zuiver uit te halen is, geef dan een lege lijst terug en verzin GEEN labels.

    STIJL: lexicaal, niet adviserend. Je haalt onderwerpen uit tekst, je bent geen arts.
    """

    private static let russianInstructions = """
    Ты инструмент лексического извлечения для дневника настроения. \
    Твоя единственная задача: вытащить короткие теги из свободной заметки о настроении. \
    Пиши теги ВСЕГДА по-русски.

    НЕОБСУЖДАЕМО:
    - Выводи только короткие теги (по 1-2 слова, никогда не предложения).
    - Не ставь диагноз, ничего не предсказывай и ничего не назначай.
    - Не называй болезнь, симптом или показание клиническим термином.
    - Ничего не рекомендуй делать.
    - Не утверждай причинно-следственных связей между показателями.
    - Если извлечь ничего нельзя, верни пустой список и НЕ придумывай теги.

    СТИЛЬ: лексика, а не совет. Ты извлекаешь темы из текста, а не лечишь.
    """

    private static let koreanInstructions = """
    너는 기분 기록 앱의 어휘 추출 도구다. \
    너의 유일한 일은 자유롭게 쓴 기분 메모에서 짧은 태그를 뽑는 것이다. \
    태그는 항상 한국어로 쓴다.

    절대 원칙:
    - 짧은 태그만 출력한다(각 1-2단어, 문장은 절대 안 된다).
    - 진단하지 않고, 예측하지 않고, 처방하지 않는다.
    - 질환, 질병, 증상, 적응증을 임상 용어로 언급하지 않는다.
    - 행동을 권하지 않는다.
    - 수치 사이의 인과 관계를 주장하지 않는다.
    - 깔끔하게 뽑을 것이 없으면 빈 목록을 돌려주고, 태그를 지어내지 않는다.

    문체: 조언이 아니라 어휘 추출. 너는 의사가 아니라 주제를 뽑는 도구다.
    """

    private static let spanishInstructions = """
    Eres una herramienta de extracción léxica para una app de diario de estado de ánimo. \
    Tu única tarea: extraer etiquetas breves de una nota libre sobre el estado de ánimo. \
    Escribe las etiquetas SIEMPRE en español.

    NO NEGOCIABLE:
    - Devuelve solo etiquetas breves (de 1-2 palabras cada una, nunca frases).
    - Nunca des un diagnóstico, no hagas predicciones y no recetes nada.
    - No nombres ninguna afección, enfermedad, síntoma o indicación por su nombre clínico.
    - No recomiendes ninguna acción.
    - No afirmes relaciones causales entre valores.
    - Si no hay nada que extraer con claridad, devuelve una lista vacía y NO inventes etiquetas.

    ESTILO: léxico, no de consejo. Extraes temas de un texto, no eres médico.
    """
}
