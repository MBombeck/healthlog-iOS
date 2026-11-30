#if DEBUG
    import Foundation

    /// **The top of Home against a server 1.50 with the ask card** (#203,
    /// server PR #1622). Under `-uitest-home-d` the digest carries three asks
    /// (a dose past its time, a check-up due, a source to reconnect) and a
    /// health score with the pillar its number leaves unsaid; the morning
    /// carries the sleep score and readiness with their short names. A "later" is answered with a success; the next read
    /// still lists the row, so the fixture is for pictures, not for walks.
    /// `-uitest-home-d-stale` makes readiness a score that is not from today.
    ///
    /// The feature keys come from the launch argument
    /// `-hl.server.featureKeys`: with `daily.asks` Home draws the ask card and
    /// the score row, with `daily.morning` alone the morning read of build
    /// 327 from the same two answers, for a picture of before and after.
    /// Invented texts only, in German as the server would send them.
    enum HomeDHermeticFixtures {
        static let argument = "-uitest-home-d"
        static let staleArgument = "-uitest-home-d-stale"

        static var isActive: Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        /// `-uitest-home-d-sentences`: the titles and sentences a server words
        /// today, before it sends the short title and state line of the ask
        /// card. Without it the asks carry texts of that short kind.
        static let sentencesArgument = "-uitest-home-d-sentences"

        private static var sentences: Bool {
            ProcessInfo.processInfo.arguments.contains(sentencesArgument)
        }

        private static var isStale: Bool {
            ProcessInfo.processInfo.arguments.contains(staleArgument)
        }

        /// `-uitest-home-d-long-lead`: a morning sentence longer than the
        /// lines beside the ring hold, as a real day words it.
        static let longLeadArgument = "-uitest-home-d-long-lead"

        private static var lead: String {
            ProcessInfo.processInfo.arguments.contains(longLeadArgument)
                ? "Dein Ruhepuls liegt seit drei Tagen über deinem üblichen Bereich, und die Herzfrequenzvariabilität ist deutlich niedriger als in den beiden Wochen davor."
                : "Heute liegen alle Werte in ihrem üblichen Bereich."
        }

        static func response(forPath path: String, method: String) -> (status: Int, body: Data)? {
            guard isActive else { return nil }
            switch (method, path) {
            case ("GET", "/api/daily/digest"):
                return (200, Data(localized(digestJSON).utf8))
            case ("GET", "/api/daily/morning"):
                return (200, Data(localized(morningJSON).utf8))
            case ("POST", "/api/daily/digest/dismiss"):
                return (200, Data(#"{"data":{"ok":true},"error":null}"#.utf8))
            default:
                return nil
            }
        }

        /// The server words its texts in the person's language. For the store
        /// pictures the fixture does the same: the German phrases below are
        /// swapped for the app's language (en, nl, es, ko); German stays.
        private static let phrases: [String: [String]] = [
            // en, nl, es, ko
            "Heute liegen alle Werte in ihrem üblichen Bereich.": [
                "All your values are in their usual range today.", "Vandaag liggen al je waarden in hun gebruikelijke bereik.",
                "Hoy todos tus valores están en su rango habitual.", "오늘은 모든 값이 평소 범위 안에 있습니다."
            ],
            "\"Naproxen\"": ["\"Naproxen\"", "\"Naproxen\"", "\"Naproxen\"", "\"Naproxen\""],
            "Fällig 20:00": ["Due 8:00 PM", "Gepland 20:00", "Pendiente 20:00", "오후 8:00 예정"],
            "\"Taillenumfang\"": ["\"Waist circumference\"", "\"Buikomvang\"", "\"Perímetro de cintura\"", "\"허리둘레\""],
            "Vorsorge fällig": ["Check-up due", "Controle gepland", "Revisión pendiente", "검진 예정"],
            "\"Getrennt\"": ["\"Disconnected\"", "\"Ontkoppeld\"", "\"Desconectado\"", "\"연결 끊김\""],
            "\"Gesundheit\"": ["\"Health\"", "\"Gezondheid\"", "\"Salud\"", "\"건강\""],
            "\"Schlafscore\"": ["\"Sleep\"", "\"Slaap\"", "\"Sueño\"", "\"수면\""],
            "\"Bereitschaft\"": ["\"Readiness\"", "\"Paraatheid\"", "\"Disposición\"", "\"준비도\""],
            "Blutdruck braucht Aufmerksamkeit": [
                "Blood pressure needs attention", "Bloeddruk vraagt aandacht", "La tensión necesita atención", "혈압에 주의가 필요합니다"
            ],
            "\"Medikamente\"": ["\"Medications\"", "\"Medicatie\"", "\"Medicamentos\"", "\"복약\""],
            "2 von 3 genommen": ["2 of 3 taken", "2 van 3 ingenomen", "2 de 3 tomadas", "3개 중 2개 복용"],
            "Die Messung deines Taillenumfangs ist seit zwei Wochen fällig.": [
                "Your waist measurement has been due for two weeks.", "Je buikomvang meten staat al twee weken open.",
                "La medición de tu cintura lleva dos semanas pendiente.", "허리둘레 측정이 2주째 밀려 있습니다."
            ],
            "Zuletzt 81 am 24. Nov.": ["Last 81 on Nov 24", "Laatst 81 op 24 nov", "Última 81 el 24 nov", "마지막 81, 11월 24일"],
            "Ruhepuls 40/100": ["Resting pulse 40/100", "Rusthartslag 40/100", "Pulso en reposo 40/100", "안정 시 맥박 40/100"],
            "Letzte Nacht": ["Last night", "Afgelopen nacht", "Anoche", "지난밤"],
            "6 Std. 25 Min., 35 Min. weniger als sonst": [
                "6 h 25 min, 35 min less than usual", "6 u 25 min, 35 min minder dan normaal",
                "6 h 25 min, 35 min menos de lo habitual", "6시간 25분, 평소보다 35분 적음"
            ],
            "Heute anders": ["Different today", "Vandaag anders", "Hoy diferente", "오늘 달라진 점"],
            "Bereitschaft im guten Bereich": [
                "Readiness in a good range", "Paraatheid in een goed bereik", "Disposición en buen rango", "준비도 양호"
            ],
            "Stimmungsstabilität: 55 von 100": [
                "Mood stability: 55 of 100", "Stemmingsstabiliteit: 55 van 100", "Estabilidad del ánimo: 55 de 100", "기분 안정성: 100 중 55"
            ],
            "Atemfrequenz: 88 von 100": [
                "Respiratory rate: 88 of 100", "Ademhalingsfrequentie: 88 van 100", "Frecuencia respiratoria: 88 de 100", "호흡수: 100 중 88"
            ],
            "Heute zu tun": ["To do today", "Vandaag te doen", "Para hoy", "오늘 할 일"],
            "\"6 Std. 25 Min.\"": ["\"6 h 25 min\"", "\"6 u 25 min\"", "\"6 h 25 min\"", "\"6시간 25분\""],
            "\"language\":\"de\"": ["\"language\":\"en\"", "\"language\":\"nl\"", "\"language\":\"es\"", "\"language\":\"ko\""]
        ]

        private static func localized(_ json: String) -> String {
            // The scores are from today in the app's own time zone, so no
            // ring reads as "not from today" when the capture day moves on.
            let parts = Calendar.current.dateComponents([.year, .month, .day], from: .now)
            let today = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            let dated = json.replacingOccurrences(of: "2026-11-27", with: today)
            return translated(dated)
        }

        private static func translated(_ json: String) -> String {
            translated(json, language: AppLanguage.current.rawValue)
        }

        static func translated(_ json: String, language: String) -> String {
            let index = switch language {
            case "en": 0
            case "nl": 1
            case "es": 2
            case "ko": 3
            default: -1
            }
            guard index >= 0 else { return json }
            // Longest first, so a sentence is swapped before a word inside it.
            return phrases.keys.sorted { $0.count > $1.count }.reduce(json) { text, german in
                text.replacingOccurrences(of: german, with: phrases[german]?[index] ?? german)
            }
        }

        private static func ask(
            kind: String,
            tier: String,
            key: String,
            title: String,
            body: String,
            primary: String,
            later: String
        ) -> String {
            #"""
            {"kind":"\#(kind)","tier":"\#(tier)","itemKey":"\#(key)","title":"\#(title)","body":"\#(body)",
             "subject":null,"actions":[\#(primary),{"labelKey":"daily.action.later","intent":"ask.later:\#(later)"}],
             "learnMore":null}
            """#
        }

        private static var asksJSON: String {
            let day = "ask-later:2026-11-27"
            return [
                ask(
                    kind: "dose_window", tier: "safety", key: "dose_window:sweep-med:2026-11-27T07:00:00.000Z",
                    title: sentences ? "Lisinopril überfällig" : "Naproxen",
                    body: sentences ? "10 mg, geplant für 08:00 Uhr." : "Fällig 20:00",
                    primary: #"{"labelKey":"daily.action.logDose","intent":"dose.log","href":"/medications"}"#,
                    later: "\(day):dose_window:sweep-med"
                ),
                ask(
                    kind: "preventive_care", tier: "due", key: "preventive_care:waist",
                    title: sentences ? "Vorsorge fällig" : "Taillenumfang",
                    body: sentences ? "Die Messung deines Taillenumfangs ist seit zwei Wochen fällig." : "Vorsorge fällig",
                    primary: #"{"labelKey":"daily.action.open","intent":"checkup.view","href":"/checkups"}"#,
                    later: "\(day):preventive_care:waist"
                ),
                ask(
                    kind: "sync_issue", tier: "due", key: "sync_issue:withings",
                    title: sentences ? "Verbindung erneuern" : "Withings",
                    body: sentences ? "Withings ist abgemeldet, seit gestern kommt nichts an." : "Getrennt",
                    primary: #"{"labelKey":"daily.action.reconnectShort","intent":"sync.reconnect","href":"/settings/integrations#withings"}"#,
                    later: "\(day):sync_issue:withings"
                )
            ]
            .joined(separator: ",")
        }

        static var digestJSON: String {
            #"""
            {"generatedAt":"2026-11-27T06:00:00.000Z","phase":"final","sleepPending":false,
             "lead":{"text":"\#(lead)","source":"signal"},
             "signalLine":null,
             "score":{"value":72,"band":"green","numberBand":"green","delta":null,"shortLabel":"Gesundheit",
                      "bandSetter":"bloodPressure","bandSetterBand":"yellow",
                      "bandSetterLine":"Blutdruck braucht Aufmerksamkeit"},
             "line":"","briefingLead":null,
             "today":[{"kind":"medication","label":"Medikamente","value":"2 von 3 genommen","href":null}],
             "worthALook":[
               {"kind":"preventive_care","itemKey":null,"title":"Vorsorge fällig",
                "body":"Die Messung deines Taillenumfangs ist seit zwei Wochen fällig.","status":"warning",
                "actions":[{"labelKey":"daily.action.viewCheckups","intent":"checkup.view","href":null}],
                "moduleKey":null}],
             "asks":[\#(asksJSON)]}
            """#
        }

        static var morningJSON: String {
            let readiness = isStale
                ? #"{"ring":{"score":null,"band":null,"fresh":false,"asOfDay":"2026-11-24"},"line":"Zuletzt 81 am 24. Nov.","shortLabel":"Bereitschaft","href":"/insights/scores/readiness"}"#
                : #"{"ring":{"score":81,"band":"green","fresh":true,"asOfDay":"2026-11-27"},"line":"Ruhepuls 40/100","shortLabel":"Bereitschaft","href":"/insights/scores/readiness"}"#
            return #"""
            {"lead":{"rank":8,"key":"in_range","text":"\#(lead)","language":"de"},
             "cards":[
               {"kind":"night","titleKey":"daily.morningCard.title.night","title":"Letzte Nacht",
                "ring":{"score":74,"band":"yellow","fresh":true,"asOfDay":"2026-11-27"},
                "lines":[{"text":"6 Std. 25 Min., 35 Min. weniger als sonst","href":null}],
                "sourceValues":[{"source":"WHOOP","label":"WHOOP Sleep Performance","value":85,"scaleMax":100,"measuredAt":"2026-11-27T05:40:00.000Z"}],
                "href":"/insights/scores/sleep"},
               {"kind":"today_different","titleKey":"daily.morningCard.title.todayDifferent","title":"Heute anders",
                "ring":{"score":81,"band":"green","fresh":true,"asOfDay":"2026-11-27"},
                "lines":[{"text":"Bereitschaft im guten Bereich","href":null},
                         {"text":"Stimmungsstabilität: 55 von 100","href":null},
                         {"text":"Atemfrequenz: 88 von 100","href":null}],
                "sourceValues":[],"href":"/insights/scores/readiness"}],
             "toDo":{"titleKey":"daily.morningCard.title.toDo","title":"Heute zu tun"},
             "scores":{
               "sleep":{"ring":{"score":74,"band":"yellow","fresh":true,"asOfDay":"2026-11-27"},"line":"6 Std. 25 Min.","shortLabel":"Schlafscore","href":"/insights/scores/sleep"},
               "readiness":\#(readiness)},
             "generatedAt":"2026-11-27T06:00:00.000Z"}
            """#
        }
    }
#endif
