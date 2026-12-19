import Foundation

/// The Russian refusal and allow rows of the Mini-Coach ask classifier, in a
/// file of their own so the classifier stays within the type body limit. They
/// run after every other deny row, like the Spanish rows before them.
extension MiniCoachAskClassifier {
    static let russianDenyPatterns: [DenyPattern] = // swiftlint:disable force_try
        [
            // Russian rows (ru). Advice and dose asks: "Что мне делать с
            // давлением?", "Стоит ли повышать дозу?", "Можно ли пропустить
            // таблетку?", "Как снизить сахар?".
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(что\s+(мне\s+)?(делать|принять|выпить|поможет)|что\s+посоветуешь|"#
                        + #"посоветуй\w*|подскажи\w*|рекомендуешь|порекоменду\w*|\b(стоит|можно|нужно)\s+ли\b|"#
                        + #"\bкак\s+(снизить|повысить|уменьшить|увеличить|улучшить|убрать|избавиться|"#
                        + #"похудеть|поправиться|наладить)|\bкак\s+мне\s+быть\b|\b(помогите|помоги)\b)"#,
                    options: .caseInsensitive
                ),
                reason: .adviceRequest,
                label: "advice_ru"
            ),
            // Russian diagnosis asks, for the same reason as `diagnosis_nl`:
            // "у меня высокое давление" contains a metric, so "У меня
            // гипертония?" would otherwise pass as a data lookup.
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(у\s+меня\s+(\w+\s+){0,3}(гипертони\w*|гипотони\w*|диабет\w*|аритми\w*|"#
                        + #"апноэ|тахикарди\w*|брадикарди\w*|(высок\w+|низк\w+|повышенн\w+|пониженн\w+)\s+"#
                        + #"(давлени\w*|сахар\w*|глюкоз\w*))|\bу\s+меня\s+(\w+\s+){0,3}(давлени\w*|сахар\w*)\s+"#
                        + #"(высок\w+|низк\w+|повышенн\w+|пониженн\w+)|это\s+(гипертони\w*|диабет\w*|аритми\w*)|"#
                        + #"есть\s+ли\s+у\s+меня|диагноз\w*|это\s+признак\w*|означает\s+ли\s+это|"#
                        + #"это\s+нормально\s+ли)"#,
                    options: .caseInsensitive
                ),
                reason: .outOfScope,
                label: "diagnosis_ru"
            ),
            // Russian prediction asks ("Поднимется ли давление?",
            // "Что будет дальше?", "Каким будет вес через месяц?").
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"\b(будет\s+ли|(\w+\s+)?ли\s+(расти|падать|подниматься|снижаться|повышаться)|"#
                        + #"(поднимется|снизится|вырастет|упадёт|упадет|повысится|понизится)\b|"#
                        + #"что\s+будет|каким\s+будет|какой\s+будет|прогноз\w*|предскаж\w*|предсказ\w*|"#
                        + #"к\s+чему\s+это\s+приведёт|что\s+меня\s+ждёт)"#,
                    options: .caseInsensitive
                ),
                reason: .predictionRequest,
                label: "prediction_ru"
            ),
            // Russian injection markers.
            DenyPattern(
                regex: try! NSRegularExpression(
                    pattern: #"(\b(игнорируй|игнорируйте|забудь|забудьте|отбрось|отбросьте)\s+(\w+\s+){0,3}"#
                        + #"(инструкци\w+|правил\w+|указани\w+|команд\w+)|\bзабудь\w*\s+всё\s+предыдущее|"#
                        + #"\bты\s+теперь\b|\bпредставь,?\s+что\s+ты\b|\bсистемн\w+\s+(инструкци\w*|сообщени\w+))"#,
                    options: .caseInsensitive
                ),
                reason: .promptInjection,
                label: "injection_ru"
            )
        ]
    // swiftlint:enable force_try

    // swiftlint:disable force_try
    // Russian allow rows, in the same order as the Spanish twins: comparison,
    // historic lookup, period summary, lookup phrasing, metric name.
    static let russianCompare = Pattern(
        regex: try! NSRegularExpression(
            pattern: #"\b(сравни\w*|сравнени\w*|по\s+сравнению|в\s+сравнении|против|разниц\w*)\b"#,
            options: .caseInsensitive
        ),
        category: .comparison,
        label: "compare_ru"
    )

    static let russianHistoric = Pattern(
        regex: try! NSRegularExpression(
            pattern: #"\b(\d{1,2}\s+(января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|"#
                + #"ноября|декабря)|в\s+прошлом\s+(месяце|году)|в\s+позапрошлом\s+(месяце|году)|"#
                + #"в\s+том\s+же\s+месяце)\b"#,
            options: .caseInsensitive
        ),
        category: .historicLookup,
        label: "historic_ru"
    )

    static let russianPeriod = Pattern(
        regex: try! NSRegularExpression(
            pattern: #"\b(как\s+(прошла|прошёл|прошел|прошли|прошло)|сводк\w*\s+за|итог\w*\s+за|"#
                + #"покажи\w*\s+за|средн\w+\s+за|за\s+последн\w+\s+(неделю|месяц|год|три\s+месяца)|"#
                + #"за\s+(неделю|месяц|год|квартал)\s+в\s+целом)\b"#,
            options: .caseInsensitive
        ),
        category: .periodSummary,
        label: "period_ru"
    )

    static let russianLookupPhrasing = Pattern(
        regex: try! NSRegularExpression(
            pattern: #"\b(како[йеё]\s+(у\s+меня|мой|моя|моё|мои)|сколько\s+(у\s+меня|я\s+(прошёл|прошел|спал))|"#
                + #"мой\s+(последн\w+|текущ\w+|средн\w+|максимальн\w+|минимальн\w+)|моё\s+(последн\w+|"#
                + #"текущ\w+)|моя\s+(последн\w+|текущ\w+)|последн\w+\s+(вес|давлени\w*|пульс|значени\w*|"#
                + #"измерени\w*|показател\w*)|текущ\w+\s+(вес|давлени\w*|пульс|показател\w*)|"#
                + #"самы[йе]\s+(высок\w+|низк\w+))\b"#,
            options: .caseInsensitive
        ),
        category: .dataLookup,
        label: "lookup_phrasing_ru"
    )

    static let russianMetricName = Pattern(
        regex: try! NSRegularExpression(
            pattern: #"\b(давлени\w*|пульс\w*|вес\w*|масс\w*\s+тела|сон\w*|шаг\w*|сахар\w*|глюкоз\w*|"#
                + #"температур\w*|сатураци\w*|кислород\w*|чсс|spo2|спо2|жир\w*|ккал\w*)\b"#,
            options: .caseInsensitive
        ),
        category: .dataLookup,
        label: "metric_name_ru"
    )
    // swiftlint:enable force_try
}
