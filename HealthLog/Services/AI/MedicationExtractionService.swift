import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Result of an on-device medication-draft extraction attempt.
///
/// `nil` draft is the contract callers (`PhotoOfMedSheet`) inspect for
/// fallback routing: any of {device-ineligible, capability-not-allowed,
/// safety-refused, framework-unavailable, generation-failed} maps to
/// `nil` so the heuristic-only path (commit 2's
/// `MedicationDraftHeuristic`) takes over.
public struct MedicationExtractionOutcome: Sendable {
    public let draft: MedicationDraft?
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
        /// OCR input was empty — neither heuristic nor FoundationModels can
        /// produce a draft from zero text. Caller routes to "type manually".
        case emptyInput
    }

    public static func success(_ draft: MedicationDraft) -> Self {
        .init(draft: draft, fallbackReason: nil)
    }

    public static func fallback(_ reason: FallbackReason) -> Self {
        .init(draft: nil, fallbackReason: reason)
    }
}

/// On-device medication-draft extraction. Wraps Apple FoundationModels'
/// `LanguageModelSession` to convert the OCR transcript into a structured
/// `MedicationDraft` suggestion. All FM output is passed through
/// `MDRSafetyFilter` before reaching the caller — if the model emits any
/// language that trips the 15-pattern matrix (predictive, prescriptive,
/// diagnostic, causal, drug-level), the outcome is `.fallback(.safetyRefused)`
/// and the caller falls back to the lexical heuristic.
///
/// **Availability:** callers don't need availability guards. The path that
/// actually invokes FoundationModels sits behind `#if canImport(FoundationModels)`
/// and checks `SystemLanguageModel.default.availability`. On
/// non-Apple-Intelligence devices the outcome maps to
/// `.fallback(.deviceIneligible)` (or one of the more specific reasons)
/// and the caller invokes `MedicationDraftHeuristic.extract(_:)` directly.
public actor MedicationExtractionService {
    /// The server-resolved AI capabilities (`/api/auth/me` `ai`).
    /// This service runs only while `.medicationExtract` allows on-device work
    /// (`onDeviceAllowed`). The default is the legacy (pre-v1.39) reading; it
    /// never consults anything a previous build persisted.
    public let aiCapabilities: any AICapabilityReading
    public let safetyFilter: MDRSafetyFilter

    public init(
        aiCapabilities: any AICapabilityReading = LegacyAICapabilities(),
        safetyFilter: MDRSafetyFilter = MDRSafetyFilter()
    ) {
        self.aiCapabilities = aiCapabilities
        self.safetyFilter = safetyFilter
    }

    /// Extracts a `MedicationDraft` from the given OCR transcript.
    ///
    /// On supported devices (iOS 26+, Apple Intelligence enabled), wraps
    /// the transcript in an `@Generable` prompt and asks the on-device LLM
    /// to fill the four fields. The result is MDR-safety-filtered and
    /// returned as `.success(draft)` — `draft.source == .foundationModels`.
    ///
    /// On any fallback path, returns `.fallback(reason)`. Callers should
    /// run `MedicationDraftHeuristic.extract(_:)` as the second-best.
    ///
    /// Caveat: this method **never** auto-confirms anything. The returned
    /// draft is always handed to the user for verification (R4 §5 MDR
    /// posture extended to extraction).
    public func extract(
        from rawText: String,
        locale: Locale = AppLanguage.current.locale
    ) async -> MedicationExtractionOutcome {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .fallback(.emptyInput)
        }

        guard aiCapabilities.allowsOnDevice(.medicationExtract) else {
            HLLog.api.info("MedicationExtractionService: capability medicationExtract does not allow on-device, route to heuristic")
            return .fallback(.capabilityNotAllowed)
        }

        #if canImport(FoundationModels)
            return await extractUsingFoundationModels(rawText: trimmed, locale: locale)
        #else
            return .fallback(.frameworkUnavailable)
        #endif
    }

    #if canImport(FoundationModels)
        private func extractUsingFoundationModels(
            rawText: String,
            locale: Locale
        ) async -> MedicationExtractionOutcome {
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

            let prompt = MedicationExtractionPrompt.build(rawText: rawText, locale: locale)
            let instructions = MedicationExtractionPrompt.instructions(locale: locale)

            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(
                    to: prompt,
                    generating: GenerableMedicationDraft.self,
                    options: GenerationOptions(temperature: 0.2)
                )
                let draft = response.content.toMedicationDraft()

                // MDR safety pass — bail if any field looks like advice / a
                // diagnostic claim / a prescriptive verb. The model is
                // instructed to stay neutral (lexical-extraction only) but
                // the filter is the belt-and-braces guarantee.
                let scrubResult = await safetyFilter.scrub(draft)
                switch scrubResult {
                case .passed:
                    return .success(draft)
                case .refused:
                    HLLog.api.error("MedicationExtractionService: safety filter refused output")
                    return .fallback(.safetyRefused)
                }
            } catch {
                HLLog.api
                    .error("MedicationExtractionService: generation failed (\(String(describing: type(of: error)), privacy: .public))")
                return .fallback(.generationFailed)
            }
        }

        private func mapAvailabilityReason(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> MedicationExtractionOutcome
            .FallbackReason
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
}

#if canImport(FoundationModels)
    /// `@Generable` mirror of `MedicationDraft`. Lives behind the
    /// `canImport(FoundationModels)` gate because Apple's macro requires
    /// the framework. Converted to the always-available POD shell via `toMedicationDraft()`.
    ///
    /// Every field is a verbatim copy of package text and is shown to the
    /// user as-is, so the guides ask for the package's own wording and never
    /// a translation. They are language-neutral English with German, Dutch
    /// and English examples: the previous German-only examples nudged the
    /// model towards German forms ("Tablette") on a Dutch pack ("tablet").
    @Generable
    struct GenerableMedicationDraft {
        @Guide(
            description: "Product name of the medication exactly as printed on the package, never translated. "
                + "No marketing words, no disease terms. Only the name."
        )
        var name: String

        @Guide(
            description: "Dose strength exactly as printed on the package (e.g. '500 mg', '0,5 mg', '100 IE/ml'). "
                + "Empty if not clearly recognisable."
        )
        var doseStrength: String

        @Guide(
            description: "Dose form exactly as printed on the package, never translated "
                + "(e.g. 'Tablette', 'Filmtablette', 'tablet', 'filmomhulde tablet', 'Kapsel', 'capsule'). "
                + "Empty if not clearly recognisable."
        )
        var doseForm: String

        @Guide(
            description: "Optional manufacturer hint from the package (company name with a suffix such as GmbH, AG, KG, B.V., N.V.). "
                + "Empty if not recognisable."
        )
        var manufacturerHint: String

        func toMedicationDraft() -> MedicationDraft {
            MedicationDraft(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                doseStrength: doseStrength.nilIfEmpty,
                doseForm: doseForm.nilIfEmpty,
                manufacturerHint: manufacturerHint.nilIfEmpty,
                source: .foundationModels
            )
        }
    }
#endif

/// `MedicationDraft` conforms to `BriefingTextProvider` so the existing
/// `MDRSafetyFilter.scrub(_:)` works without a parallel interface. All four
/// fields are surfaced for scanning — the filter's per-pattern regex catches
/// any clinical-claim language that might slip into the dose-form or
/// manufacturer fields (defensive: the FM is instructed to stay lexical-only,
/// but the filter doesn't trust the instruction).
extension MedicationDraft: BriefingTextProvider {
    public var allTextFields: [String] {
        [name, doseStrength ?? "", doseForm ?? "", manufacturerHint ?? ""]
    }
}

/// Locale-aware prompt + instructions builder for the medication-extraction
/// pass. Kept in a dedicated enum so the prompt strings live close to the
/// safety contract they enforce (R4 §7.2 system-prompt template pattern,
/// extended to text-extraction).
enum MedicationExtractionPrompt {
    static func build(rawText: String, locale: Locale) -> String {
        switch AppLanguage.resolve(locale) {
        case .nl:
            """
            OCR-transcript van een foto van een medicijnverpakking:
            \"\"\"
            \(rawText)
            \"\"\"

            Haal eruit: productnaam, sterkte, toedieningsvorm, fabrikanthint. \
            Gebruik ALLEEN tekstdelen die letterlijk in het transcript staan, en vertaal niets. \
            Als een veld niet duidelijk herkenbaar is, laat het leeg. \
            Leid NIET af waarvoor het middel dient, wat de indicatie is of wat de klinische werking is.
            """
        case .en, .zhHans:
            """
            OCR transcript from a medication-package photo:
            \"\"\"
            \(rawText)
            \"\"\"

            Extract: product name, dose-strength, dose form, manufacturer hint. \
            Use ONLY substrings that appear verbatim in the transcript. \
            If a field is not clearly present, leave it empty. \
            Do NOT infer the drug's use, indication, or any clinical effect.
            """
        case .de:
            """
            OCR-Transkript eines Medikamenten-Packungsfotos:
            \"\"\"
            \(rawText)
            \"\"\"

            Extrahiere: Produktname, Dosisstärke, Darreichungsform, Hersteller-Hinweis. \
            Verwende NUR Textstellen, die im Transkript wortwörtlich vorkommen. \
            Wenn ein Feld nicht eindeutig erkennbar ist, lass es leer. \
            Schließe NICHT auf die Indikation, den Anwendungszweck oder die klinische Wirkung.
            """
        case .ko:
            """
            약 포장 사진의 OCR 텍스트:
            \"\"\"
            \(rawText)
            \"\"\"

            뽑을 항목: 제품명, 함량, 제형, 제조사 단서. \
            OCR 텍스트에 글자 그대로 나오는 부분만 쓰고, 아무것도 번역하지 마라. \
            항목이 분명하게 보이지 않으면 비워 둔다. \
            약의 용도, 적응증, 임상적 효과는 추론하지 마라.
            """
        case .es:
            spanishPrompt(rawText: rawText)
        case .ru:
            russianPrompt(rawText: rawText)
        }
    }

    /// The Russian prompt, outside ``build(rawText:locale:)`` to keep that function short.
    private static func russianPrompt(rawText: String) -> String {
        """
        OCR-текст с фотографии упаковки лекарства:
        \"\"\"
        \(rawText)
        \"\"\"

        Извлеки: название продукта, дозировку, форму выпуска, подсказку о производителе. \
        Используй ТОЛЬКО те фрагменты, которые дословно есть в тексте, и ничего не переводи. \
        Если поле не видно явно, оставь его пустым. \
        НЕ делай выводов о назначении препарата, показаниях или клиническом действии.
        """
    }

    /// The Spanish prompt, outside ``build(rawText:locale:)`` to keep that function short.
    private static func spanishPrompt(rawText: String) -> String {
        """
        Transcripción OCR de una foto del envase de un medicamento:
        \"\"\"
        \(rawText)
        \"\"\"

        Extrae: nombre del producto, concentración, forma farmacéutica, pista del fabricante. \
        Usa SOLO fragmentos que aparezcan literalmente en la transcripción, y no traduzcas nada. \
        Si un campo no se reconoce con claridad, déjalo vacío. \
        NO deduzcas para qué sirve el medicamento, cuál es su indicación ni su efecto clínico.
        """
    }

    /// The system-instruction text for one interface language. Outside the
    /// `FoundationModels` gate so tests can pin every language's guardrails.
    ///
    /// Unlike the prose surfaces, no block asks for output "in" a language:
    /// every field is a verbatim copy of the package text, so the Dutch,
    /// Korean and Spanish blocks say "translate nothing" where the others say
    /// "verbatim".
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
    You are a lexical-extraction tool for a German health-journal app. \
    Your only job is to copy four fields out of an OCR transcript: product name, dose-strength, dose form, manufacturer hint.

    NON-NEGOTIABLE:
    - Output only text that appears verbatim in the transcript.
    - Never invent or paraphrase a drug name.
    - Never explain what the drug does.
    - Never diagnose, predict, or prescribe.
    - Never reference a condition, disease, or symptom.
    - If a field is not clearly present, leave it empty.

    STYLE: lexical, not advisory. You are a copy-out function, not a doctor.
    """

    /// The fourth rule used to read "Diagnostiziere, sage nichts vorher,
    /// verordne nichts", which tells the model to diagnose; it now forbids it
    /// like the English and Dutch rows.
    private static let germanInstructions = """
    Du bist ein lexikalisches Extraktions-Werkzeug für eine deutsche Gesundheits-Tagebuch-App. \
    Deine einzige Aufgabe: vier Felder aus einem OCR-Transkript kopieren: Produktname, Dosisstärke, Darreichungsform, Hersteller-Hinweis.

    UNVERHANDELBAR:
    - Gib nur Textstellen aus, die im Transkript wortwörtlich vorkommen.
    - Erfinde oder umformuliere niemals einen Medikamentennamen.
    - Erkläre niemals, was das Medikament bewirkt.
    - Diagnostiziere nichts, sage nichts vorher, verordne nichts.
    - Erwähne keine Krankheit, kein Symptom, keine Indikation.
    - Wenn ein Feld nicht eindeutig erkennbar ist, lass es leer.

    STIL: lexikalisch, nicht beratend. Du bist eine Kopier-Funktion, kein Arzt.
    """

    private static let dutchInstructions = """
    Je bent een lexicaal extractiehulpmiddel voor een gezondheidsdagboek-app. \
    Je enige taak: vier velden uit een OCR-transcript kopiëren: productnaam, sterkte, toedieningsvorm, fabrikanthint.

    NIET ONDERHANDELBAAR:
    - Geef alleen tekstdelen die letterlijk in het transcript staan, en vertaal niets.
    - Verzin of herformuleer nooit een medicijnnaam.
    - Leg nooit uit wat het medicijn doet.
    - Stel geen diagnose, voorspel niets en schrijf niets voor.
    - Noem geen aandoening, symptoom of indicatie.
    - Als een veld niet duidelijk herkenbaar is, laat het leeg.

    STIJL: lexicaal, niet adviserend. Je bent een kopieerfunctie, geen arts.
    """

    private static let russianInstructions = """
    Ты инструмент лексического извлечения для медицинского дневника. \
    Твоя единственная задача: скопировать четыре поля из OCR-текста: название продукта, \
    дозировку, форму выпуска, подсказку о производителе.

    НЕОБСУЖДАЕМО:
    - Выводи только те фрагменты, которые дословно есть в тексте, и ничего не переводи.
    - Никогда не придумывай и не переформулируй название препарата.
    - Никогда не объясняй, что делает препарат.
    - Не ставь диагноз, ничего не предсказывай и ничего не назначай.
    - Не упоминай болезнь, симптом или показание.
    - Если поле не видно явно, оставь его пустым.

    СТИЛЬ: лексика, а не совет. Ты функция копирования, а не врач.
    """

    private static let koreanInstructions = """
    너는 건강 기록 앱의 어휘 추출 도구다. \
    너의 유일한 일은 OCR 텍스트에서 항목 네 개를 그대로 옮겨 적는 것이다: 제품명, 함량, 제형, 제조사 단서.

    절대 원칙:
    - OCR 텍스트에 글자 그대로 나오는 부분만 출력하고, 아무것도 번역하지 않는다.
    - 약 이름을 지어내거나 바꿔 쓰지 않는다.
    - 약이 무슨 작용을 하는지 설명하지 않는다.
    - 진단하지 않고, 예측하지 않고, 처방하지 않는다.
    - 질환, 증상, 적응증을 언급하지 않는다.
    - 항목이 분명하게 보이지 않으면 비워 둔다.

    문체: 조언이 아니라 어휘 추출. 너는 의사가 아니라 옮겨 적는 기능이다.
    """

    private static let spanishInstructions = """
    Eres una herramienta de extracción léxica para una app de diario de salud. \
    Tu única tarea: copiar cuatro campos de una transcripción OCR: nombre del producto, concentración, forma farmacéutica, pista del fabricante.

    NO NEGOCIABLE:
    - Devuelve solo fragmentos que aparezcan literalmente en la transcripción, y no traduzcas nada.
    - Nunca inventes ni reformules el nombre de un medicamento.
    - Nunca expliques lo que hace el medicamento.
    - No des ningún diagnóstico, no hagas predicciones y no recetes nada.
    - No nombres ninguna afección, síntoma o indicación.
    - Si un campo no se reconoce con claridad, déjalo vacío.

    ESTILO: léxico, no de consejo. Eres una función de copia, no un médico.
    """
}

// `String.nilIfEmpty` is provided by `Util/AppEnvironment.swift` as an
// internal-scope helper. We reuse it here instead of redeclaring so the
// trimming semantics stay consistent project-wide.
