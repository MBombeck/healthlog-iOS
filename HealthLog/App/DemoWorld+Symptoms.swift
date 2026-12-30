import Foundation

/// Symptoms, the server's feature keys and the demo's own words.
extension DemoWorld {
    // MARK: - Feature keys

    /// What `GET /api/version` names in the demo: the server 1.50 keys the
    /// app knows and the demo's fixtures can answer (the start page of the
    /// store pictures, the score pages, imaging, workouts). A key without a
    /// fixture behind it would open a surface that answers nothing.
    static let features = [
        "daily.asks", "daily.morning", "daily.scores-short-labels",
        "insights.score-origin", "insights.score-detail-v2",
        "records.imaging",
        "activity.calendar-change", "settings.workouts-summary-layout", "workouts.list-vocabulary",
        "sleep.night-rating"
    ]

    /// Reads the demo answers itself, ahead of the fixtures.
    static func ownRead(path: String, query: [URLQueryItem]) -> DemoMode.Answer? {
        switch path {
        case "/api/version":
            return answer(["data": ["version": "1.50.0", "features": features], "error": NSNull()])
        case "/api/insights/generate":
            return answer(["insights": briefing, "revalidating": false, "hasProvider": true, "generationFailed": false])
        case "/api/symptoms/definitions":
            return answer(["data": ["definitions": symptomDefinitions, "limit": 30], "error": NSNull()])
        case "/api/symptoms/events":
            let episode = query.first { $0.name == "episodeId" }?.value
            let events = shared.symptomEvents().filter { ($0["episodeId"] as? String) == episode }
            return answer(["data": ["events": events, "limit": 500, "hasMore": false], "error": NSNull()])
        case EmergencyProfileRepository.path:
            return answer(["data": emergencyProfile, "error": NSNull()])
        default:
            return nil
        }
    }

    /// The emergency profile of the demo person (#280).
    private static var emergencyProfile: Object {
        [
            "bloodType": "A_POS", "organDonor": "YES", "advanceDirective": "EXISTS",
            "contacts": "Alex, 0151 0000000", "contactsUnreadable": false,
            "implants": NSNull(), "implantsUnreadable": false,
            "note": NSNull(), "noteUnreadable": false
        ]
    }

    // MARK: - Briefing

    /// The daily briefing of the demo: a prepared text, like every assistant
    /// answer in the demo, over the digest the Insights page reads.
    static var briefing: Object {
        var insights: Object = ["recommendations": [Any](), "citations": [Any](), "warnings": [Any]()]
        if let url = URL(string: DemoMode.baseURL.absoluteString + "/api/insights/comprehensive"),
           let json = parse(FixtureRouter.answer(for: URLRequest(url: url)).body) as? Object
        {
            insights.merge(json) { _, new in new }
        }
        let paragraph = AppLanguage.current.pick(
            de: "Ein Beispiel-Briefing für das Demo-Konto. Dein Blutdruck lag diese Woche etwas über deinem Zielbereich, "
                + "Schlaf und Ruhepuls blieben im gewohnten Bereich. Mit weiteren Messungen siehst du, wie sie sich entwickeln.",
            en: "A sample briefing for the demo account. Your blood pressure was a little above your target range this week, "
                + "while sleep and resting pulse stayed in their usual range. More readings show how they develop.",
            nl: "Een voorbeeldbriefing voor het demo-account. Je bloeddruk lag deze week iets boven je doelbereik, "
                + "slaap en rusthartslag bleven in hun gebruikelijke bereik. Met meer metingen zie je hoe ze zich ontwikkelen.",
            ko: "데모 계정의 예시 브리핑입니다. 이번 주 혈압은 목표 범위보다 조금 높았고, "
                + "수면과 안정 시 맥박은 평소 범위에 머물렀습니다. 측정을 더 하면 변화를 볼 수 있습니다.",
            es: "Un resumen de ejemplo para la cuenta demo. Tu tensión estuvo esta semana algo por encima de tu rango objetivo, "
                + "mientras el sueño y el pulso en reposo se mantuvieron en su rango habitual. Con más mediciones verás cómo evolucionan.",
            ru: "Пример сводки для демо-аккаунта. На этой неделе ваше давление было немного выше целевого диапазона, "
                + "а сон и пульс в покое оставались в привычных пределах. Новые измерения покажут, как они меняются."
        )
        insights["summary"] = paragraph
        insights["dailyBriefing"] = ["paragraph": paragraph, "keyFindings": [Any](), "signalsOfDay": [Any]()]
        insights["hasProvider"] = true
        insights["provider"] = "anthropic"
        return insights
    }

    func briefingWrite(method: String, path: String) -> DemoMode.Answer? {
        guard method == "POST", path == "/api/insights/generate" else { return nil }
        return Self.answer(["insights": Self.briefing, "cached": false])
    }

    // MARK: - Symptoms

    private static var symptomDefinitions: [Object] {
        let language = AppLanguage.current
        let names = [
            (
                "demo-sym-headache",
                language.pick(de: "Kopfschmerzen", en: "Headache", nl: "Hoofdpijn", ko: "두통", es: "Dolor de cabeza", ru: "Головная боль")
            ),
            (
                "demo-sym-fatigue",
                language.pick(de: "Müdigkeit", en: "Fatigue", nl: "Vermoeidheid", ko: "피로", es: "Cansancio", ru: "Усталость")
            ),
            ("demo-sym-nausea", language.pick(de: "Übelkeit", en: "Nausea", nl: "Misselijkheid", ko: "메스꺼움", es: "Náuseas", ru: "Тошнота")),
            ("demo-sym-cough", language.pick(de: "Husten", en: "Cough", nl: "Hoest", ko: "기침", es: "Tos", ru: "Кашель")),
            (
                "demo-sym-dizziness",
                language.pick(de: "Schwindel", en: "Dizziness", nl: "Duizeligheid", ko: "어지러움", es: "Mareo", ru: "Головокружение")
            )
        ]
        return names.enumerated().map { index, entry in
            [
                "id": entry.0, "label": entry.1, "icon": NSNull(), "sortOrder": index, "isActive": true,
                "recent": ["count30d": 0, "maxIntensity30d": NSNull(), "lastOccurredAt": NSNull()]
            ]
        }
    }

    /// One headache two days ago, so the list is not empty, and what the
    /// person logged.
    func symptomEvents() -> [Object] {
        let (created, edits, deleted) = withState { ($0.symptoms, $0.symptomEdits, $0.deletedSymptoms) }
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -2, to: calendar.startOfDay(for: .now)) ?? .now
        let at = Self.stamp(calendar.date(byAdding: .hour, value: 15, to: day) ?? day)
        let seeded: Object = [
            "id": "demo-sym-e1", "definitionId": "demo-sym-headache", "occurredAt": at, "intensity": 4,
            "note": NSNull(), "episodeId": NSNull(), "createdAt": at, "updatedAt": at
        ]
        return (created + [seeded]).compactMap { event -> Object? in
            guard let id = event["id"] as? String, !deleted.contains(id) else { return nil }
            return edits[id].map { event.merging($0) { _, new in new } } ?? event
        }
        .sorted { (Self.date($0["occurredAt"]) ?? .distantPast) > (Self.date($1["occurredAt"]) ?? .distantPast) }
    }

    func symptomWrite(method: String, parts: [String], body: Object) -> DemoMode.Answer? {
        guard parts.count >= 3, parts[0] == "api", parts[1] == "symptoms", parts[2] == "events" else { return nil }
        switch (method, parts.count) {
        case ("POST", 3):
            let now = Self.stamp(.now)
            var event: Object = [
                "occurredAt": now, "intensity": 5, "note": NSNull(), "episodeId": NSNull(),
                "createdAt": now, "updatedAt": now
            ]
            event.merge(body.filter { !($0.value is NSNull) }) { _, new in new }
            event["id"] = nextID("sym")
            withState { $0.symptoms.insert(event, at: 0) }
            return Self.answer(["data": event, "error": NSNull()], status: 201)
        case ("PATCH", 4), ("PUT", 4):
            let id = parts[3]
            withState { state in
                if let index = state.symptoms.firstIndex(where: { $0["id"] as? String == id }) {
                    state.symptoms[index].merge(body) { _, new in new }
                } else {
                    state.symptomEdits[id, default: [:]].merge(body) { _, new in new }
                }
            }
            let event = symptomEvents().first { $0["id"] as? String == id } ?? body
            return Self.answer(["data": event, "error": NSNull()])
        case ("DELETE", 4):
            let id = parts[3]
            withState { state in
                state.symptoms.removeAll { $0["id"] as? String == id }
                state.deletedSymptoms.insert(id)
            }
            return Self.ok()
        default:
            return nil
        }
    }

    // MARK: - Words

    /// German fixture texts the shared tables do not translate themselves,
    /// in the order en, nl, es, ko (the start page's own table
    /// `HomeDHermeticFixtures.translated` runs first).
    static let phrases: [String: [String]] = [
        "Deine Bereitschaft liegt heute bei 78. Die Herzfrequenzvariabilität trägt am meisten, der Schlaf der letzten Nacht bremst leicht.": [
            "Your readiness is 78 today. Heart rate variability contributes most; last night's sleep holds it back a little.",
            "Je paraatheid is vandaag 78. Hartslagvariabiliteit draagt het meest bij, de slaap van afgelopen nacht remt licht.",
            "Tu disposición hoy es 78. La variabilidad de la frecuencia cardíaca aporta más; el sueño de anoche la frena un poco.",
            "오늘 준비도는 78입니다. 심박 변이도가 가장 크게 기여하고, 지난밤 수면이 약간 끌어내립니다."
        ],
        "Dein Schlafscore liegt bei 69. Dauer und Effizienz waren gut, die Regelmäßigkeit deiner Schlafzeiten zieht den Wert nach unten.": [
            "Your sleep score is 69. Duration and efficiency were good; irregular sleep times pull it down.",
            "Je slaapscore is 69. Duur en efficiëntie waren goed, onregelmatige slaaptijden trekken hem omlaag.",
            "Tu puntuación de sueño es 69. Duración y eficiencia fueron buenas; los horarios irregulares la bajan.",
            "수면 점수는 69입니다. 수면 시간과 효율은 좋았지만 불규칙한 취침 시간이 점수를 낮춥니다."
        ],
        "Deine Erholung liegt bei 83 und damit über deinem Schnitt der letzten 30 Tage.": [
            "Your recovery is 83, above your average of the last 30 days.",
            "Je herstel is 83, boven je gemiddelde van de afgelopen 30 dagen.",
            "Tu recuperación es 83, por encima de tu media de los últimos 30 días.",
            "회복 점수는 83으로 지난 30일 평균보다 높습니다."
        ],
        "Deine Belastung liegt heute bei 46, ein mittlerer Tag.": [
            "Your strain is 46 today, a moderate day.",
            "Je belasting is vandaag 46, een gemiddelde dag.",
            "Tu esfuerzo hoy es 46, un día moderado.",
            "오늘 부하는 46으로 보통 수준입니다."
        ],
        "Dein Stress liegt heute bei 71 und damit höher als an den meisten Tagen.": [
            "Your stress is 71 today, higher than on most days.",
            "Je stress is vandaag 71, hoger dan op de meeste dagen.",
            "Tu estrés hoy es 71, más alto que la mayoría de los días.",
            "오늘 스트레스는 71로 대부분의 날보다 높습니다."
        ],
        "Über dem Zielbereich": ["Above the target range", "Boven het doelbereik", "Por encima del rango objetivo", "목표 범위 초과"],
        "\"Gewicht\"": ["\"Weight\"", "\"Gewicht\"", "\"Peso\"", "\"체중\""],
        "\"Blutdruck\"": ["\"Blood pressure\"", "\"Bloeddruk\"", "\"Tensión arterial\"", "\"혈압\""],
        "\"Schlaf\"": ["\"Sleep\"", "\"Slaap\"", "\"Sueño\"", "\"수면\""],
        "\"Puls\"": ["\"Pulse\"", "\"Hartslag\"", "\"Pulso\"", "\"맥박\""]
    ]

    /// The demo's words in the app's language.
    static func translated(_ text: String) -> String {
        let language = AppLanguage.current.rawValue
        var result = HomeDHermeticFixtures.translated(text, language: language)
        let index = switch language {
        case "en": 0
        case "nl": 1
        case "es": 2
        case "ko": 3
        default: -1
        }
        guard index >= 0 else { return result }
        for (german, words) in phrases where result.contains(german) {
            result = result.replacingOccurrences(of: german, with: words[index])
        }
        return result
    }
}
