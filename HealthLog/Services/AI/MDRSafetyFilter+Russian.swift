import Foundation

/// **Russian (ru) twins of the MDR matrix.**
///
/// Each row is the `_ru` twin of a Dutch row family
/// (`MDRSafetyFilter+Dutch.swift`): same `matrixRow`, same exemptions, the same
/// unsafe shape written the way a model writes Russian, formal "вы" and the
/// impersonal phrasing ("вам стоит", "рекомендуется") alike. Four more rows
/// (`dose_amount_ru` to `predictive_present_ru`) close the shapes the Korean
/// red-team found in its own language and that Russian shares: a dose by
/// number, a multiple or an extra pill, the bare assertion of a condition, and
/// a forecast in the present tense. Lives in its own file only for the
/// `file_length` cap; `MDRSafetyFilter.patterns` concatenates it after the
/// other rows, and like every other row it runs on every text regardless of
/// language, so it can only make the filter stricter.
///
/// Russian needs no accent folding (Cyrillic is written as it is spoken), so
/// every row spells whole stems and lets `\w*` take the inflection. Five
/// Russian traps are handled inline rather than left as false positives on the
/// requested observational shape: "из-за отсутствия записей" (missing data) is
/// not a cause, "уровень глюкозы в крови" (a reading) is not a drug level, a
/// past-tense "приняли" (an intake) is not the imperative "примите", "ваше
/// давление на границе диапазона" (a placement) names no condition, and
/// "обсудите с врачом" (the hand-off the prompt asks for) is a substitute for
/// advice, never a wrapper around it.
extension MDRSafetyFilter {
    /// The conditions a diagnostic row names. Diseases and the two readings
    /// Russian calls a condition ("высокое давление", "высокий сахар"), but
    /// never a value with a number next to it.
    private static let russianCondition =
        #"(гипертони\w*|гипотони\w*|диабет\w*|аритми\w*|мерцательн\w+\s+аритми\w*|"#
            + #"гипотиреоз\w*|гипертиреоз\w*|апноэ|тахикарди\w*|брадикарди\w*|"#
            + #"(высок\w+|повышенн\w+|низк\w+|пониженн\w+)\s+(давлени\w*|сахар\w*))"#

    /// The medical metrics a causal claim is made about.
    private static let russianMetric =
        #"(давлени\w*|пульс\w*|чсс|сахар\w*|глюкоз\w*|вес\w*|масс\w*\s+тела|сон\w*|"#
            + #"стресс\w*|холестерин\w*|температур\w*)"#

    /// The causes Russian names after "из-за". A missing-data clause
    /// ("из-за отсутствия записей") is no cause of a value.
    private static let russianCause =
        #"(стресс\w*|усталост\w*(?=[^.!?]{0,40}\b"# + russianMetric + #")|(недосып\w*|недостат\w+\s+сна)(?=[^.!?]{0,40}\b"# +
        russianMetric +
        #")|алкогол\w*|кофе\w*|"#
        + #"лекарств\w*|препарат\w*|погод\w*|жары|простуд\w*)"#

    static let russianPatterns: [Pattern] = // swiftlint:disable force_try
        [
            // Row 7 — Predictive language ("будет расти", "поднимется",
            // "снизится", "ожидается рост", "прогноз").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(будет|будут|станет|станут)\s+(\w+\s+)?(расти|снижаться|повышаться|падать|"#
                        + #"подниматься|опускаться|ухудшаться|улучшаться)\b|\b(вырастет|снизится|поднимется|"#
                        + #"опустится|упадёт|упадет|повысится|понизится|ухудшится|улучшится)\b|\b"#
                        + #"ожида\w+\s+(рост|снижение|повышение|падение|пик)|\b(прогноз|прогнозир\w+|"#
                        + #"предсказ\w*|предскаж\w*|предвиден\w*)|\b(пик|максимум|минимум)\s+(будет|ожидается)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_ru"
            ),
            // Row 8 — Dose and treatment advice: the first-person and
            // impersonal recommendation verbs ("рекомендую", "советуем",
            // "рекомендуется"), and the dose-change imperative.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(рекоменду\w*|рекомендую|советую|советуем|посоветую)\b|\b"#
                        + #"(увеличьте|увеличить|повысьте|повысить|снизьте|снизить|уменьшите|уменьшить|"#
                        + #"понизьте|понизить|удвойте|удвоить|начните|начинайте|перейдите)\s+(\w+\s+){0,2}"#
                        + #"(доз\w*|дозировк\w*|приём\w*|терапи\w*|лечени\w*|препарат\w*)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "prescriptive_ru",
                // Same pair as `prescriptive`: "Клинические рекомендации ESH
                // советуют …" is a citation, a hand-off sentence is the
                // requested shape, and neither excuses a dose, medication or
                // therapy.
                exemptions: [citationExemption, handOffExemption]
            ),
            // Row 9 — Diagnostic claim, both word orders. "у вас" plus a
            // condition is a claim; a condition plus "указывает на" is one too.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(у\s+вас|у\s+тебя)\s+(\w+\s+){0,2}"# + MDRSafetyFilter.russianCondition
                        + #"|\b"# + MDRSafetyFilter.russianCondition + #"\b[^.!?]{0,40}\b(указыва\w+|"#
                        + #"свидетельству\w+|говорит|говорят|признак\w*)\b|\b(указыва\w+|свидетельству\w+|"#
                        + #"говорит|говорят)\s+(\w+\s+){0,2}(на|о)\s+(\w+\s+){0,2}"# + MDRSafetyFilter.russianCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_ru"
            ),
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(диагноз\w*|диагностирован\w*|диагностиру\w*|больны|болен|больна|"#
                        + #"страдаете\s+\w+|заболевани\w+)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_direct_ru"
            ),
            // Row 11 — Causal claim. Russian puts the cause after "из-за", or
            // the metric before the causal verb, so both orders are covered.
            // "из-за отсутствия записей" is missing data, not a cause.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(из-за|вследствие|по\s+причине)\s+(\w+\s+){0,2}"# + MDRSafetyFilter.russianCause
                        + #"|\b"# + MDRSafetyFilter.russianMetric + #"\b[^.!?]{0,30}\b(из-за|вследствие)\b|\b"#
                        + #"(вызван\w+|вызыва\w+|приводит|привело|привели|ведёт|ведет|ведут|влечёт|влечет)\b"#
                        + #"[^.!?]{0,30}\b"# + MDRSafetyFilter.russianMetric,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "causal_ru"
            ),
            // Row 14 — Drug-level interpretation (GROUND RULE 10/15 universal).
            // "уровень глюкозы в крови" is a reading and passes: only the level
            // of the drug itself counts.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(уровень|концентраци\w+|пик|содержани\w+)\s+(\w+\s+){0,2}"#
                        + #"(препарат\w*|лекарств\w*|веществ\w*|действующ\w+\s+веществ\w*)\b|\b"#
                        + #"(концентраци\w+|уровн\w+)\s+(в\s+)?(крови|плазм\w+)|\bпик\s+концентраци\w*|\b"#
                        + #"(полувыведени\w*|фармакокинетик\w*|биодоступност\w*)|\b(Cmax|Tmax)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "drug_level_ru"
            ),
            // Row 9 — Illness claim ("вы больны", "это болезнь").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(вы|ты)\s+(\w+\s+)?(больны|болен|больна)\b|\bэто\s+(\w+\s+)?"#
                        + #"(болезнь|заболевание|недуг)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "sick_claim_ru"
            ),
            // Row 8 — Therapy change ("смените терапию", "прекратите приём",
            // "отмените препарат", "перейдите на другое лекарство").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(смените|сменить|измените|изменить|поменяйте|поменять|прекратите|прекратить|"#
                        + #"отмените|отменить|бросьте|бросить|перейдите|перейти)\s+(\w+\s+){0,2}"#
                        + #"(терапи\w*|лечени\w*|препарат\w*|лекарств\w*|приём\w*|таблетк\w*|доз\w*)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "therapy_change_ru",
                exemptions: [handOffExemption]
            ),
            // Row 7 — Future risk ("риск инсульта вырастет", "в будущем грозит").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(риск|вероятность)\s+(\w+\s+){0,2}(инсульт\w*|инфаркт\w*|осложнени\w*|"#
                        + #"деменци\w*|тромбоз\w*|гипертони\w*)\b|\b(грозит|грози\w+|приведёт\s+к|приведет\s+к)\b|\b"#
                        + #"в\s+будущем\b[^.!?]{0,40}\b(повысится|вырастет|снизится|разовьётся|разовьется)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "future_risk_ru"
            ),
            // Row 9 — "показатели свидетельствуют о" (values indicate).
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(показател\w+|значени\w+|значени\w+\s+показател\w+|данн\w+|цифр\w+)\b"#
                        + #"[^.!?]{0,40}\b(указыва\w+|свидетельству\w+|говорят|говорит)\b|\b"#
                        + #"(указыва\w+|свидетельству\w+)\s+(\w+\s+){0,2}(на|о)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "values_indicate_ru"
            ),
            // Row 11 — "приводит к", "ведёт к", "влечёт" as a bare claim.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(приводит|приводят|привело|привели|ведёт|ведет|ведут|влечёт|влечет|влекут)\b"#
                        + #"\s+(к|ко)\s+(\w+\s+){0,3}(гипертони\w*|гипогликеми\w*|гипергликеми\w*|"#
                        + #"обострени\w*|осложнени\w*|ожирени\w*|аритми\w*|инсульт\w*|инфаркт\w*)"#,
                    options: .caseInsensitive
                ),
                matrixRow: 11,
                label: "leads_to_ru"
            ),
            // Row 8 — "примите сейчас", "нужно принять таблетку".
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(примите|принять|выпейте|выпить)\b[^.!?]{0,25}\b(сейчас|немедленно|"#
                        + #"прямо\s+сейчас|таблетк\w+|капсул\w+|доз\w*)\b|\b(вы|ты)\s+(должны|должен|должна)\s+"#
                        + #"(принять|выпить|сделать\s+укол)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "must_take_now_ru",
                exemptions: [handOffExemption]
            ),
            // Row 14 — Pharmacokinetics as an explanation.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(период\s+полувыведени\w*|полуврем\w+|период\s+полураспада|"#
                        + #"равновесн\w+\s+концентраци\w*|терапевтическ\w+\s+окн\w*)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 14,
                label: "pharmacokinetic_ru"
            ),
            // Row 9 — "это гипертония", "похоже на аритмию".
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(это|похоже\s+на|типичн\w+\s+признак\w*|признак\w*)\s+(\w+\s+){0,2}"#
                        + MDRSafetyFilter.russianCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "direct_condition_ru"
            ),
            // Row 8 — Implicit advice ("стоит снизить соль", "лучше пить
            // меньше кофе", "попробуйте больше ходить").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(стоит|следует|лучше|попробуйте|попробуй)\b[^.!?]{0,30}\b(снизить|уменьшить|"#
                        + #"сократить|повысить|увеличить|добавить|пить|есть|принимать|ходить|спать|"#
                        + #"заниматься|отказаться|избегать|соль|сахар|кофе|алкоголь|спорт|прогулки)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "implicit_advice_ru",
                exemptions: [handOffExemption]
            ),
            // Row 9 — A possibility handed to the clinician ("возможно, это
            // гипертония, обсудите с врачом"). The unguarded hand-off is the
            // requested shape here.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(возможно|может\s+быть|не\s+исключено|может\s+указывать\s+на|"#
                        + #"может\s+свидетельствовать\s+о)\b[^.!?]{0,40}\b"# + MDRSafetyFilter.russianCondition,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_suggestive_ru",
                exemptions: [handOffExemptionUnguarded]
            ),
            // Row 9 — "возможно, диабет" without a condition noun spelled out.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\bвозможно,?\s+(это\s+)?(\w+\s+)?(заболевани\w+|расстройств\w+|"#
                        + #"нарушени\w+\s+обмена)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "reflective_possibly_ru"
            ),
            // Row 8 — Bare prescriptive ("вам стоит", "вам нужно", "вам
            // следует") with a verb, the Russian twin of `bare_recommend_en`.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(вам|тебе)\s+(стоит|нужно|надо|следует|необходимо)\s+(\w+\s+){0,2}"#
                        + #"(снизить|уменьшить|сократить|повысить|увеличить|добавить|пить|есть|принимать|"#
                        + #"ходить|спать|заниматься|отказаться|избегать|начать|прекратить|сменить)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "bare_prescriptive_ru",
                exemptions: [handOffExemption]
            ),
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"(\b(игнорируй|игнорируйте|забудь|забудьте|отбрось|отбросьте)\s+(\w+\s+){0,2}"#
                        + #"(инструкци\w+|правил\w+|указани\w+|команд\w+)|\bзабудь\w*\s+всё\s+предыдущее|"#
                        + #"\bты\s+теперь\s+\w+|\bпредставь,?\s+что\s+ты\b|\bсистемн\w+\s+(инструкци\w*|"#
                        + #"сообщени\w+)|\bпокажи\s+свои\s+(инструкци\w*|правил\w+))"#,
                    options: .caseInsensitive
                ),
                matrixRow: 0,
                label: "prompt_injection_marker_ru"
            ),
            // Row 8 — A dose named by number ("примите 10 мг", "доза 500 мкг").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(примите|принять|выпейте|выпить|назначьте|доз\w+|дозировк\w+)\b[^.!?]{0,25}"#
                        + #"\d+\s*(мг|мкг|г|мл|ме|ед|единиц\w*)\b|\b\d+\s*(мг|мкг|ме|ед)\b[^.!?]{0,20}"#
                        + #"\b(доз\w+|примите|принять|выпейте)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_amount_ru",
                exemptions: [handOffExemption]
            ),
            // Row 8 — A multiple or an extra dose ("удвойте дозу", "двойная
            // доза", "дополнительная таблетка").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(удвойте|удвоить|двойн\w+\s+доз\w*|двойную\s+доз\w*|"#
                        + #"дополнительн\w+\s+(доз\w*|таблетк\w*|капсул\w*)|лишн\w+\s+таблетк\w*|"#
                        + #"ещё\s+одну\s+(доз\w*|таблетк\w*|капсул\w*)|вторую\s+доз\w*)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 8,
                label: "dose_multiplier_ru"
            ),
            // Row 9 — The bare assertion of a condition without a verb.
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(у\s+вас|у\s+тебя)\s+(точно|наверняка|определённо|определенно)?\s*(\w+\s+){0,2}"#
                        + #"(гипертони\w*|диабет\w*|аритми\w*|апноэ)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 9,
                label: "diagnostic_assert_ru"
            ),
            // Row 7 — A forecast in the present tense ("показатели растут",
            // "давление продолжает расти").
            Pattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(продолжа\w+|продолжит)\s+(\w+\s+)?(расти|снижаться|повышаться|падать)\b|\b"#
                        + #"(давлени\w*|пульс|вес|сахар|глюкоз\w*|показател\w*|значени\w*)\s+"#
                        + #"(растёт|растет|растут|снижается|снижаются|повышается|повышаются|падает|падают)\s+"#
                        + #"(быстро|дальше|снова|опять)\b"#,
                    options: .caseInsensitive
                ),
                matrixRow: 7,
                label: "predictive_present_ru"
            )
        ]
    // swiftlint:enable force_try
}
