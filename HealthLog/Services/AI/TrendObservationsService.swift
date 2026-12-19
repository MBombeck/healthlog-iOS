import Foundation

#if canImport(FoundationModels)
    import FoundationModels
#endif

/// Result of an on-device trend-observation attempt for a single metric.
///
/// `nil` payload is the contract per-metric Insights cards inspect for
/// fallback routing — any of {device-ineligible, safety-refused,
/// capability-not-allowed, framework-not-importable, insufficient-data} maps to
/// `nil` so the server-comprehensive path takes over (R4 use-case B).
public struct TrendObservationOutcome: Sendable {
    public let observation: TrendObservation?
    public let fallbackReason: FallbackReason?

    public enum FallbackReason: String, Sendable {
        case deviceIneligible
        case appleIntelligenceDisabled
        case modelNotReady
        case capabilityNotAllowed
        /// WO-171: the on-device model writes no free-form health text
        /// (`OnDeviceHealthText`).
        case retiredForHealthText
        case safetyRefused
        case generationFailed
        case frameworkUnavailable
        /// ``OnDeviceLanguageGate`` is closed for the interface language:
        /// the model or the MDR filter does not speak it. Never answered in
        /// another language instead.
        case languageUnsupported
        case insufficientData
    }

    public static func success(_ observation: TrendObservation) -> Self {
        .init(observation: observation, fallbackReason: nil)
    }

    public static func fallback(_ reason: FallbackReason) -> Self {
        .init(observation: nil, fallbackReason: reason)
    }
}

/// On-device trend-observations service. Wraps Apple FoundationModels'
/// `LanguageModelSession` behind a single `observe(...)` entry per metric.
/// Mirrors `OnDeviceBriefingService` (I-1 template) verbatim — same
/// availability gate, same capability short-circuit, same MDRSafetyFilter
/// post-process, same locale switch.
///
/// **Availability:** the path that actually invokes FoundationModels sits
/// behind `#if canImport(FoundationModels)` and checks
/// `SystemLanguageModel.default.availability` per R4 §4.2 step 5.
public actor TrendObservationsService {
    /// The server-resolved AI capabilities (`/api/auth/me` `ai`).
    /// This service runs only while `.statusText` allows on-device work
    /// (`onDeviceAllowed`). The default is the legacy (pre-v1.39) reading; it
    /// never consults anything a previous build persisted.
    public let aiCapabilities: any AICapabilityReading
    public let safetyFilter: MDRSafetyFilter

    /// Minimum samples in the window for a meaningful trend call. Below
    /// this we short-circuit with `.insufficientData` and never spend a
    /// FoundationModels inference (R4 §2.7 — context-window discipline).
    public static let minimumSamplesForTrend = 5

    public init(
        aiCapabilities: any AICapabilityReading = LegacyAICapabilities(),
        safetyFilter: MDRSafetyFilter = MDRSafetyFilter()
    ) {
        self.aiCapabilities = aiCapabilities
        self.safetyFilter = safetyFilter
    }

    /// Generates a trend observation for a single metric from its
    /// time-ordered series in the 30-day-or-longer window. Caller decides
    /// the window length; the service does the digest internally.
    ///
    /// Returns `TrendObservationOutcome.success(_:)` on the happy path and
    /// `TrendObservationOutcome.fallback(_:)` for every reason callers
    /// should hand off to the server-comprehensive route.
    public func observe(
        metric: MetricKind,
        series: [Measurement],
        locale: Locale
    ) async -> TrendObservationOutcome {
        // Per-metric observations are status notes: they follow
        // the server-resolved `statusText` capability (`onDeviceAllowed`), so
        // the operator's and the person's decisions hold on the device too.
        guard aiCapabilities.allowsOnDevice(.statusText) else {
            HLLog.api.info("TrendObservationsService: capability statusText does not allow on-device")
            return .fallback(.capabilityNotAllowed)
        }

        // Pre-compute the structural facts (sample count, delta, direction)
        // so the model receives a tight digest and we can short-circuit
        // sparse data without an inference call.
        let scalars = Self.scalarSeries(series, kind: metric)
        guard scalars.count >= Self.minimumSamplesForTrend else {
            return .fallback(.insufficientData)
        }
        let delta = Self.delta(scalars)
        let direction = Self.direction(scalars)

        // WO-171: the on-device model writes no free-form health text
        // (`OnDeviceHealthText`); callers take their deterministic path.
        guard OnDeviceHealthText.isEnabled else { return .fallback(.retiredForHealthText) }

        #if canImport(FoundationModels)
            return await generateUsingFoundationModels(
                metric: metric,
                series: series,
                scalars: scalars,
                delta: delta,
                direction: direction,
                locale: locale
            )
        #else
            return .fallback(.frameworkUnavailable)
        #endif
    }

    // MARK: - Pure helpers (testable without FoundationModels)

    /// Extracts a scalar series from `[Measurement]` for the given metric.
    /// Blood-pressure folds to systolic (the canonical primary per
    /// `MeasurementSeries.primary`). Non-matching kinds are filtered out.
    static func scalarSeries(_ series: [Measurement], kind: MetricKind) -> [Double] {
        series
            .filter { $0.kind == kind }
            .sorted(by: { $0.recordedAt < $1.recordedAt })
            .compactMap { measurement -> Double? in
                switch measurement.value {
                case let .scalar(value): value
                case let .bloodPressure(systolic, _): systolic
                }
            }
    }

    /// Window delta = last - first. Returns `nil` for empty input.
    static func delta(_ scalars: [Double]) -> Double? {
        guard let first = scalars.first, let last = scalars.last, scalars.count >= 2 else {
            return nil
        }
        return last - first
    }

    /// Direction heuristic. We deliberately keep this in the service
    /// (not in the model) so the model is constrained to *describe* what
    /// we already computed — never to extrapolate (MDR row 7).
    static func direction(_ scalars: [Double]) -> TrendObservationDirection {
        guard scalars.count >= minimumSamplesForTrend else {
            return .insufficientData
        }
        guard let delta = delta(scalars), let first = scalars.first, first != 0 else {
            return .stable
        }
        let relative = abs(delta) / abs(first)
        // < 2% change: stable. The threshold is intentionally conservative
        // so we don't manufacture trends from noise.
        guard relative >= 0.02 else {
            // Could still be "mixed" (high variance, zero drift). Detect
            // that via mid-window swing.
            return hasHighVariance(scalars) ? .mixed : .stable
        }
        return delta > 0 ? .rising : .falling
    }

    /// Mid-window peak-to-trough swing relative to mean. Used by
    /// `direction(_:)` to label noisy series as `.mixed` rather than
    /// `.stable` when net drift is small.
    private static func hasHighVariance(_ scalars: [Double]) -> Bool {
        guard let min = scalars.min(), let max = scalars.max() else { return false }
        let mean = scalars.reduce(0, +) / Double(scalars.count)
        guard mean != 0 else { return false }
        return (max - min) / abs(mean) > 0.15
    }

    #if canImport(FoundationModels)
        private func generateUsingFoundationModels(
            metric: MetricKind,
            series: [Measurement],
            scalars: [Double],
            delta: Double?,
            direction: TrendObservationDirection,
            locale: Locale
        ) async -> TrendObservationOutcome {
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

            let prompt = TrendObservationPrompt.build(
                metric: metric,
                scalars: scalars,
                delta: delta,
                direction: direction,
                seriesCount: series.count,
                locale: locale
            )
            let instructions = TrendObservationPrompt.instructions(locale: locale)

            do {
                let session = LanguageModelSession(instructions: instructions)
                let response = try await session.respond(
                    to: prompt,
                    generating: GenerableTrendObservation.self,
                    options: GenerationOptions(temperature: 0.3)
                )
                var observation = response.content.toTrendObservation(
                    metric: metric,
                    delta: delta,
                    direction: direction
                )
                let scrubResult = await safetyFilter.scrub(observation)
                switch scrubResult {
                case .passed:
                    observation.safetyApplied = true
                    return .success(observation)
                case .refused:
                    HLLog.api.error("TrendObservationsService: safety filter refused output")
                    return .fallback(.safetyRefused)
                }
            } catch {
                HLLog.api.error(
                    "TrendObservationsService: generation failed (\(String(describing: type(of: error)), privacy: .public))"
                )
                return .fallback(.generationFailed)
            }
        }

        private func mapAvailabilityReason(
            _ reason: SystemLanguageModel.Availability.UnavailableReason
        ) -> TrendObservationOutcome.FallbackReason {
            switch reason {
            case .deviceNotEligible:
                .deviceIneligible
            case .appleIntelligenceNotEnabled:
                .appleIntelligenceDisabled
            case .modelNotReady:
                .modelNotReady
            @unknown default:
                .deviceIneligible
            }
        }
    #endif
}

#if canImport(FoundationModels)
    /// `@Generable` mirror of `TrendObservation`. Lives behind the
    /// `canImport(FoundationModels)` gate because Apple's macro requires
    /// the framework. Converted to the always-available POD shell via
    /// `toTrendObservation(...)` for storage + rendering.
    ///
    /// The `@Guide` descriptions are language-neutral English (they are baked
    /// in at compile time and cannot follow the session locale); the
    /// instructions name the output language.
    @Generable
    struct GenerableTrendObservation {
        @Guide(
            description: "One calm, observational sentence that describes the trend factually, "
                + "in the language the instructions require. Never diagnostic, never predictive, never prescriptive."
        )
        var observation: String

        @Guide(description: "Self-assessment of the data basis: 0.0 when data is thin, 1.0 when it is ample.")
        var confidence: Float

        func toTrendObservation(
            metric: MetricKind,
            delta: Double?,
            direction: TrendObservationDirection
        ) -> TrendObservation {
            TrendObservation(
                observation: observation,
                metric: metric,
                delta: delta,
                direction: direction,
                confidence: confidence,
                safetyApplied: false
            )
        }
    }
#endif

/// Locale-aware prompt + instructions builder for trend observations.
/// Kept in a dedicated enum so the prompt strings live close to the
/// safety contract they enforce.
enum TrendObservationPrompt {
    static func build(
        metric: MetricKind,
        scalars: [Double],
        delta: Double?,
        direction: TrendObservationDirection,
        seriesCount: Int,
        locale: Locale
    ) -> String {
        let language = AppLanguage.resolve(locale)
        let unit = metric.unit
        let metricLabel = metric.displayName
        // Pin numeric formatting to the invariant POSIX locale.
        // This prompt can flow to a server-routed / external model where a
        // device-locale comma decimal ("5,5") is ambiguous or mis-tokenised;
        // emit canonical dot-decimal regardless of the device's locale. The
        // prose language still follows the user's locale (`language` switch).
        let posix = Locale(identifier: "en_US_POSIX")
        let firstStr = scalars.first.map { String(format: "%.1f", locale: posix, $0) } ?? "—"
        let lastStr = scalars.last.map { String(format: "%.1f", locale: posix, $0) } ?? "—"
        let deltaStr = delta.map { String(format: "%+.1f", locale: posix, $0) } ?? "—"
        let directionStr = direction.rawValue
        switch language {
        case .en, .zhHans:
            return """
            Metric: \(metricLabel)
            Window: last 30 days (\(seriesCount) samples)
            Start: \(firstStr) \(unit)
            End: \(lastStr) \(unit)
            Delta: \(deltaStr) \(unit)
            Computed direction: \(directionStr)

            Write one calm, observational sentence describing what the data shows. \
            Stay strictly observational. Never diagnose, never predict, never prescribe.
            """
        case .nl:
            return """
            Meting: \(metricLabel)
            Tijdvenster: laatste 30 dagen (\(seriesCount) metingen)
            Begin: \(firstStr) \(unit)
            Einde: \(lastStr) \(unit)
            Delta: \(deltaStr) \(unit)
            Berekende richting: \(directionStr)

            Schrijf één rustige, beschrijvende zin die de trend feitelijk beschrijft. \
            Blijf strikt beschrijvend. Nooit diagnosticeren, voorspellen of voorschrijven.
            """
        case .de:
            return """
            Metrik: \(metricLabel)
            Zeitfenster: letzte 30 Tage (\(seriesCount) Messungen)
            Start: \(firstStr) \(unit)
            Ende: \(lastStr) \(unit)
            Delta: \(deltaStr) \(unit)
            Berechnete Richtung: \(directionStr)

            Schreibe einen ruhigen, beobachtenden Satz, der den Trend faktisch beschreibt. \
            Bleibe streng beobachtend. Niemals diagnostizieren, vorhersagen oder verordnen.
            """
        case .ko:
            return """
            지표: \(metricLabel)
            기간: 최근 30일(측정 \(seriesCount)건)
            시작: \(firstStr) \(unit)
            끝: \(lastStr) \(unit)
            변화량: \(deltaStr) \(unit)
            계산된 방향: \(directionStr)

            데이터가 보여 주는 추세를 사실대로 설명하는 차분하고 관찰 중심의 문장 하나를 해요체로 써라. \
            철저히 관찰만 한다. 진단, 예측, 처방은 절대 하지 않는다.
            """
        case .es:
            return spanishPrompt(metricLabel, seriesCount, unit, [firstStr, lastStr, deltaStr, directionStr])
        case .ru:
            return russianPrompt(metricLabel, seriesCount, unit, [firstStr, lastStr, deltaStr, directionStr])
        }
    }

    /// The Spanish prompt, outside ``build`` to keep that function short.
    /// `values` holds start, end, delta and the computed direction, formatted.
    private static func spanishPrompt(_ metricLabel: String, _ seriesCount: Int, _ unit: String, _ values: [String]) -> String {
        let (firstStr, lastStr, deltaStr, directionStr) = (values[0], values[1], values[2], values[3])
        return """
        Métrica: \(metricLabel)
        Periodo: últimos 30 días (\(seriesCount) mediciones)
        Inicio: \(firstStr) \(unit)
        Final: \(lastStr) \(unit)
        Delta: \(deltaStr) \(unit)
        Dirección calculada: \(directionStr)

        Escribe una sola frase tranquila y descriptiva, en español y tuteando, que describa la tendencia tal como es. \
        Limítate a describir. Nunca diagnostiques, hagas predicciones ni recetes.
        """
    }

    /// The Russian prompt, outside ``build`` to keep that function short.
    /// `values` holds start, end, delta and the computed direction, formatted.
    private static func russianPrompt(_ metricLabel: String, _ seriesCount: Int, _ unit: String, _ values: [String]) -> String {
        let (firstStr, lastStr, deltaStr, directionStr) = (values[0], values[1], values[2], values[3])
        return """
        Показатель: \(metricLabel)
        Период: последние 30 дней (измерений: \(seriesCount))
        Начало: \(firstStr) \(unit)
        Конец: \(lastStr) \(unit)
        Изменение: \(deltaStr) \(unit)
        Вычисленное направление: \(directionStr)

        Напиши одно спокойное предложение по наблюдениям, по-русски, обращаясь на «вы», \
        которое описывает тренд по факту. Только наблюдения: не ставь диагноз, не \
        предсказывай и не назначай лечение.
        """
    }

    /// The system-instruction text for one interface language. Outside the
    /// `FoundationModels` gate so tests can pin every language's guardrails.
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
    You are a calm, factual trend-observation voice for a German/English health-journal app.

    NON-NEGOTIABLE:
    - Never make medical diagnoses.
    - Never recommend doses or therapy changes.
    - Never interpret drug levels.
    - Never claim causal links between metrics.
    - Never predict ("will rise", "will fall").
    - Defer to a doctor if values look unusual.

    STYLE: observational, not advisory. One sentence. Use concrete numbers from the data.
    """

    private static let germanInstructions = """
    Du bist eine ruhige, sachliche Trend-Beobachtungs-Stimme für eine deutsche \
    Gesundheits-Tagebuch-App. Schreibe IMMER auf Deutsch in du-Form.

    UNVERHANDELBAR:
    - Du gibst niemals medizinische Diagnosen.
    - Du empfiehlst niemals Dosierungen oder Therapieänderungen.
    - Du interpretierst niemals Wirkstoffspiegel.
    - Du behauptest niemals kausale Zusammenhänge zwischen Werten.
    - Du sagst nichts vorher ("wird steigen", "wird sinken").
    - Bei Auffälligkeiten verweise auf den Arzt.

    STIL: beobachtend, nicht ratend. Ein Satz. Konkrete Zahlen aus den Daten verwenden.
    """

    private static let dutchInstructions = """
    Je bent een rustige, zakelijke stem voor trendobservaties in een \
    gezondheidsdagboek-app. Schrijf ALTIJD in het Nederlands, in je-vorm.

    NIET ONDERHANDELBAAR:
    - Je stelt nooit een medische diagnose.
    - Je raadt nooit doseringen of therapiewijzigingen aan.
    - Je interpreteert nooit medicijnspiegels.
    - Je beweert nooit oorzakelijke verbanden tussen waarden.
    - Je voorspelt niets ("gaat stijgen", "gaat dalen").
    - Bij opvallende waarden verwijs je naar de arts, met de woorden "bespreek dit met je arts".

    STIJL: beschrijvend, niet adviserend. Eén zin. Gebruik concrete getallen uit de gegevens.
    """

    private static let koreanInstructions = """
    너는 건강 기록 앱의 차분하고 사실적인 추세 관찰 목소리다. \
    항상 한국어 해요체로 쓴다.

    절대 원칙:
    - 의학적 진단을 절대 내리지 않는다.
    - 용량이나 치료 변경을 절대 권하지 않는다.
    - 약물 농도를 절대 해석하지 않는다.
    - 수치 사이의 인과 관계를 절대 주장하지 않는다.
    - 아무것도 예측하지 않는다("오를 거예요", "내려갈 거예요").
    - 눈에 띄는 수치가 있으면 의사와 상의하도록 안내하고, "의사와 상의해 보세요"라는 말을 쓴다.

    문체: 조언이 아니라 관찰. 한 문장. 데이터에 있는 구체적인 숫자를 쓴다.
    """

    private static let spanishInstructions = """
    Eres una voz tranquila y objetiva para las observaciones de tendencia de una \
    app de diario de salud. Escribe SIEMPRE en español, tuteando.

    NO NEGOCIABLE:
    - Nunca das un diagnóstico médico.
    - Nunca recomiendas dosis ni cambios de terapia.
    - Nunca interpretas niveles de fármacos en sangre.
    - Nunca afirmas relaciones causales entre valores.
    - No haces predicciones ("va a subir", "va a bajar").
    - Si los valores llaman la atención, remites al médico con las palabras "coméntalo con tu médico".

    ESTILO: descriptivo, no de consejo. Una sola frase. Usa cifras concretas de los datos.
    """

    private static let russianInstructions = """
    Ты спокойный, деловой голос для наблюдений за трендами в приложении \
    дневника здоровья. Пиши ВСЕГДА по-русски, обращаясь на «вы».

    НЕОБСУЖДАЕМО:
    - Никогда не ставь медицинский диагноз.
    - Никогда не рекомендуй дозы или изменения терапии.
    - Никогда не интерпретируй концентрацию препарата в крови.
    - Никогда не утверждай причинно-следственных связей между показателями.
    - Никогда не предсказывай ("будет расти", "снизится").
    - Если значения выглядят необычно, направь к врачу словами "обсудите это с врачом".

    СТИЛЬ: наблюдение, а не совет. Одно предложение. Используй конкретные числа из данных.
    """
}
