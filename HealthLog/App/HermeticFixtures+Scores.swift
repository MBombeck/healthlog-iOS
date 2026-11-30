#if DEBUG
    import Foundation

    /// **Every score of the Insights tab with what its detail shows, for the
    /// picture walk.**
    ///
    /// Under `-uitest-scores` the derived routes answer the six 0 to 100
    /// scores in the shapes of a 1.50 server: Readiness with its components,
    /// the sleep score with its sub-scores, recovery as HealthLog's own blend
    /// (with components), strain and stress as estimates. The single route
    /// adds the assessment the detail reads on open. With
    /// `-uitest-scores-device` recovery is a WHOOP recovery (no components)
    /// and strain the device's own day strain, so the detail of a device
    /// value is on the pictures too. With `-uitest-scores-stale` the
    /// readiness rests on an earlier day ("not from today"). The health
    /// score gets its 30-day course and a pillar report with one pillar in
    /// each band, so its page shows the course and the banded pillar rings.
    /// Everything is invented.
    enum ScoresFixtures {
        static let argument = "-uitest-scores"
        static let deviceArgument = "-uitest-scores-device"
        static let staleArgument = "-uitest-scores-stale"
        /// The score page "Verlauf": `/api/version` names
        /// `insights.score-detail-v2` and the single derived route carries
        /// `detail` (#203) for readiness, the sleep score, the health
        /// score, stress and strain: a month ending today, the parts with
        /// their readings against the usual, the method as criteria rows.
        static let v2Argument = "-uitest-scores-v2"
        /// With the page: the health score holds its wellbeing pillar back
        /// for safety signposting (`withheld`).
        static let withheldArgument = "-uitest-scores-withheld"

        static var isActive: Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        static var isDevice: Bool {
            ProcessInfo.processInfo.arguments.contains(deviceArgument)
        }

        static var isStale: Bool {
            ProcessInfo.processInfo.arguments.contains(staleArgument)
        }

        static var isV2: Bool {
            ProcessInfo.processInfo.arguments.contains(v2Argument)
        }

        static let metrics = ["READINESS", "SLEEP_SCORE", "RECOVERY_SCORE", "STRAIN_SCORE", "STRESS_SCORE"]

        static func response(for request: URLRequest) -> (status: Int, body: Data)? {
            guard isActive, let url = request.url, (request.httpMethod ?? "GET") == "GET" else { return nil }
            if url.path.hasPrefix("/api/insights/derived/batch") {
                let rows = metrics.map { "\"\($0)\":\(metricJSON($0, assessment: false))" }.joined(separator: ",")
                return envelope(#"{"metrics":{\#(rows)}}"#)
            }
            if isV2, url.path == "/api/version" {
                return envelope(#"{"version":"1.50.0","features":["insights.score-origin","insights.score-detail-v2"]}"#)
            }
            if isV2, url.path == "/api/insights/score-history" {
                let days = Int(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "days" }?.value ?? "") ?? 30
                let points = V2.history(count: min(days, 120))
                return envelope(
                    #"{"days":\#(days),"points":[\#(points.map { #"{"day":"\#($0.day)","value":\#($0.value),"seamBreak":false}"# }.joined(separator: ","))],"band":null}"#
                )
            }
            if url.path == "/api/insights/score-history" {
                let points = (0 ..< 30).map { day in
                    #"{"day":"2026-05-\#(String(format: "%02d", day + 1))","value":\#(70 + (day * 7) % 9),"seamBreak":false}"#
                }
                return envelope(#"{"score":"HEALTH_SCORE","days":30,"points":[\#(points.joined(separator: ","))],"band":null}"#)
            }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.path == "/api/analytics", query.isEmpty {
                return envelope(pillarReport)
            }
            if url.path == "/api/insights/derived" {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard let metric = items.first(where: { $0.name == "metric" })?.value else { return nil }
                let day = items.first(where: { $0.name == "day" })?.value
                if isV2, V2.pages.contains(metric) {
                    return envelope(V2.metricJSON(metric, day: day))
                }
                guard metrics.contains(metric) else { return nil }
                return envelope(metricJSON(metric, assessment: true))
            }
            return nil
        }

        /// One pillar in each band and one without a band (an older server's row).
        private static let pillarReport = #"""
        {"healthScore":{"pillars":[
          {"id":"BLOOD_PRESSURE","domain":"cardiometabolic","result":{"status":"ok","value":{"score":84,"band":"green","observed":{}}}},
          {"id":"ACTIVITY","domain":"lifestyle","result":{"status":"ok","value":{"score":61,"band":"yellow","observed":{}}}},
          {"id":"SLEEP","domain":"lifestyle","result":{"status":"ok","value":{"score":44,"band":"red","observed":{}}}},
          {"id":"WELLBEING","domain":"mental","result":{"status":"ok","value":{"score":72,"observed":{}}}}
        ]},"summaries":{}}
        """#

        private static func envelope(_ data: String) -> (status: Int, body: Data) {
            (200, Data(#"{"data":\#(data),"error":null}"#.utf8))
        }

        private static func series(ending score: Int) -> String {
            let offsets = [-6, -3, 0, 2, -1, -4, -2, 1, 4, 2, 0, -2, 1, 3, 5, 3, 1, -1, -3, -1, 2, 4, 2, 0, -2, 1, 3, 1, -1, 0]
            return "[" + offsets.map { String(score + $0) }.joined(separator: ",") + "]"
        }

        private struct Row {
            let key: String
            let value: Int
            let weight: Double

            init(_ key: String, _ value: Int, _ weight: Double) {
                self.key = key
                self.value = value
                self.weight = weight
            }
        }

        private static func rows(_ entries: [Row]) -> String {
            "[" + entries.map { #"{"key":"\#($0.key)","value":\#($0.value),"weight":\#($0.weight)}"# }.joined(separator: ",") + "]"
        }

        private static let readinessRows = [
            Row("hrv", 82, 0.35), Row("rhr", 74, 0.25), Row("sleep", 69, 0.25), Row("respiratory", 88, 0.15)
        ]

        private static let sleepRows = [
            Row("sufficiency", 72, 0.3), Row("efficiency", 81, 0.25), Row("consistency", 58, 0.2),
            Row("timing", 64, 0.1), Row("composition", 70, 0.15)
        ]

        /// What differs per score: the number, its band, the extra value
        /// fields, the inputs and the assessment text.
        private struct Shape {
            var score: Int
            var band = "green"
            var extra = ""
            var inputs = #"["rhr","hrv","sleep"]"#
            var text: String
        }

        private static func shape(_ metric: String) -> Shape {
            switch metric {
            case "READINESS":
                Shape(
                    score: 78,
                    extra: isStale
                        ? #","components":\#(rows(readinessRows)),"fresh":false,"asOfDay":"2026-06-14""#
                        : #","components":\#(rows(readinessRows)),"fresh":true"#,
                    text: "Deine Bereitschaft liegt heute bei 78. Die Herzfrequenzvariabilität trägt am meisten, der Schlaf der letzten Nacht bremst leicht."
                )
            case "SLEEP_SCORE":
                Shape(
                    score: 69,
                    band: "yellow",
                    extra: #","subScores":\#(rows(sleepRows)),"fresh":true,"rhythmNights":9,"rhythmMinNights":5"#,
                    text: "Dein Schlafscore liegt bei 69. Dauer und Effizienz waren gut, die Regelmäßigkeit deiner Schlafzeiten zieht den Wert nach unten."
                )
            case "RECOVERY_SCORE":
                Shape(
                    score: 83,
                    extra: isDevice ? "" : #","components":\#(rows(readinessRows))"#,
                    inputs: isDevice ? #"["WHOOP_RECOVERY"]"# : #"["rhr","hrv","sleep"]"#,
                    text: "Deine Erholung liegt bei 83 und damit über deinem Schnitt der letzten 30 Tage."
                )
            case "STRAIN_SCORE":
                Shape(
                    score: 46,
                    extra: isDevice ? #","device":{"value":12.4,"scaleMax":21}"# : "",
                    inputs: #"["active_energy","heart_rate"]"#,
                    text: "Deine Belastung liegt heute bei 46, ein mittlerer Tag."
                )
            default:
                Shape(
                    score: 71,
                    band: "red",
                    inputs: #"["hrv"]"#,
                    text: "Dein Stress liegt heute bei 71 und damit höher als an den meisten Tagen."
                )
            }
        }

        private static func metricJSON(_ metric: String, assessment: Bool) -> String {
            let shape = shape(metric)
            let (score, band, extra, inputs, text) = (shape.score, shape.band, shape.extra, shape.inputs, shape.text)
            let assessmentJSON = assessment
                ? #"{"text":"\#(text)","source":"deterministic","updatedAt":"2026-06-16T07:00:00.000Z"}"#
                : "null"
            return """
            {"metric":"\(metric)","status":"ok",
             "value":{"score":\(score),"band":"\(band)","trendDelta":2,"series":\(series(ending: score))\(extra)},
             "coverage":{"requiredInputs":4,"presentInputs":4,"historyDays":30,"missing":[]},
             "confidence":{"score":88,"band":"high"},
             "provenance":{"inputs":\(inputs),"source":"DAY","windowDays":30,
              "computedAt":"2026-06-16T07:00:00.000Z"},
             "reason":null,"assessment":\(assessmentJSON),"revalidating":false}
            """
        }
    }

    extension ScoresFixtures {
        /// The answers of the page "Verlauf": a month ending today, and the
        /// page of any day of it (`detail`, #203).
        enum V2 {
            static let pages: Set<String> = ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE", "STRESS_SCORE", "STRAIN_SCORE"]

            private static let offsets = [4, 2, 5, 5, 5, 5, 4, 5, 6, 6, 5, 7, 1, 5, 2, 0, 0, 2, -1, 1, 2, 1, -1, -1, -2, 0, 0, -5, 1, 8]

            /// The stored days ending today, oldest first.
            static func history(count: Int = 30) -> [(day: String, value: Int)] {
                let today = Date()
                return (0 ..< count).map { index in
                    let back = count - 1 - index
                    let date = Calendar.current.date(byAdding: .day, value: -back, to: today) ?? today
                    return (BerlinDayKey.string(for: date), 80 + offsets[offsets.count - 1 - back % offsets.count])
                }
            }

            private static func isLoad(_ metric: String) -> Bool {
                metric == "STRESS_SCORE" || metric == "STRAIN_SCORE"
            }

            /// The score of a load reads the other way round: 100 minus the course.
            private static func value(_ metric: String, _ raw: Int) -> Int {
                isLoad(metric) ? 100 - raw + (metric == "STRAIN_SCORE" ? 30 : 0) : raw
            }

            private static func band(_ metric: String, _ score: Int) -> String {
                if metric == "STRAIN_SCORE", isDevice { return "null" }
                if isLoad(metric) { return score <= 33 ? #""green""# : score <= 66 ? #""yellow""# : #""red""# }
                return score >= 70 ? #""green""# : score >= 50 ? #""yellow""# : #""red""#
            }

            static func metricJSON(_ metric: String, day asked: String?) -> String {
                var days = history().map { (day: $0.day, value: value(metric, $0.value)) }
                // A device's day strain today: 12.4 of 21 as the server's share
                // of the scale (59), the number of the ring and of the bar.
                if metric == "STRAIN_SCORE", isDevice, let last = days.indices.last {
                    days[last].value = Int((12.4 / 21 * 100).rounded())
                }
                let today = days.last?.day ?? BerlinDayKey.string()
                let day = asked ?? today
                let score = days.first { $0.day == day }?.value
                let parts = isLoad(metric) ? "" : components(metric)
                let count = parts.isEmpty ? 0 : parts.components(separatedBy: #""key""#).count - 1
                let withheld = metric == "HEALTH_SCORE" && ProcessInfo.processInfo.arguments.contains(withheldArgument)
                    ? #"["WELLBEING"]"# : "[]"
                let detail = """
                {"metric":"\(metric)","day":"\(day)","today":"\(today)","score":\(score.map(String.init) ?? "null"),
                 "band":\(score.map { band(metric, $0) } ?? "null"),
                 "coverage":{"present":\(count),"required":\(count)},"comparison":{"mean30":\(value(metric, 80))},
                 "withheld":\(withheld),"components":[\(parts)],
                 "days":[\(days.map { #"{"day":"\#($0.day)","value":\#($0.value)}"# }.joined(separator: ","))],
                 "method":\(method(metric))}
                """
                return """
                {"metric":"\(metric)","status":"ok",
                 "value":{"score":\(score ?? 80),"band":"green","fresh":true,"asOfDay":"\(day)"},
                 "coverage":{"requiredInputs":5,"presentInputs":5,"historyDays":30,"missing":[]},
                 "confidence":{"score":88,"band":"high"},
                 "provenance":{"inputs":["rhr","hrv","sleep"],"source":"DAY","windowDays":30,
                  "computedAt":"2026-06-16T07:00:00.000Z"},
                 "reason":null,"assessment":null,"revalidating":false,"detail":\(detail)}
                """
            }

            private static func part(
                _ key: String,
                _ value: Int,
                _ weight: Double,
                _ observed: String,
                usual: String?,
                route: String? = nil
            ) -> String {
                let usual = usual.map { #"{"value":\#($0)}"# } ?? "null"
                let route = route.map { #""\#($0)""# } ?? "null"
                return #"{"key":"\#(key)","value":\#(value),"weight":\#(weight),"observed":\#(observed),"usual":\#(usual),"valuesRoute":\#(route)}"#
            }

            private static func observed(_ value: Double, _ unit: String, label: String? = nil) -> String {
                #"{"value":\#(value),"unit":"\#(unit)","asOf":"2026-11-29","label":\#(label.map { #""\#($0)""# } ?? "null")}"#
            }

            private static func components(_ metric: String) -> String {
                switch metric {
                case "SLEEP_SCORE":
                    [
                        part("sufficiency", 100, 0.3, observed(468, "min"), usual: "450", route: "/insights/sleep"),
                        part("efficiency", 95, 0.25, observed(94, "%"), usual: "89"),
                        part("consistency", 32, 0.2, observed(74, "sd-min"), usual: "40"),
                        part("composition", 100, 0.15, observed(41, "%"), usual: "36"),
                        part("timing", 56, 0.1, observed(250, "clock"), usual: "200")
                    ].joined(separator: ",")
                case "HEALTH_SCORE":
                    [
                        part(
                            "BLOOD_PRESSURE",
                            84,
                            0.3,
                            observed(128, "mmHg", label: "128/82 mmHg"),
                            usual: nil,
                            route: "/insights/blood-pressure"
                        ),
                        part("ACTIVITY", 61, 0.25, observed(8432, "steps/day"), usual: nil, route: "/insights/steps"),
                        part("SLEEP", 44, 0.25, observed(402, "min/night"), usual: nil, route: "/insights/sleep"),
                        part("ADIPOSITY", 72, 0.2, observed(0.52, "ratio"), usual: nil, route: "/insights/waist-to-height")
                    ].joined(separator: ",")
                default:
                    [
                        part("rhr", 100, 0.25, observed(54, "bpm"), usual: "58", route: "/insights/resting-pulse"),
                        part("hrv", 96, 0.25, observed(52, "ms"), usual: "46", route: "/insights/hrv"),
                        part("sleep", 79, 0.24, observed(79, "score"), usual: "75", route: "/insights/sleep"),
                        part("mood", 62, 0.15, observed(62, "score"), usual: "74", route: "/insights/mood"),
                        part("respiratory", 45, 0.1, observed(14.2, "breaths/min"), usual: "14.6")
                    ].joined(separator: ",")
                }
            }

            private static func method(_ metric: String) -> String {
                let keys: [[String]] = switch metric {
                case "SLEEP_SCORE":
                    [
                        ["sufficiency", "0.3", #""night","count":1,"against":null"#],
                        ["efficiency", "0.25", #""night","count":1,"against":null"#],
                        ["consistency", "0.2", #""night","count":14,"against":null"#],
                        ["composition", "0.15", #""night","count":1,"against":null"#],
                        ["timing", "0.1", #""night","count":14,"against":null"#]
                    ]
                case "HEALTH_SCORE":
                    [
                        ["BLOOD_PRESSURE", "0.3", #""day","count":30,"against":null"#],
                        ["ACTIVITY", "0.25", #""day","count":30,"against":null"#],
                        ["SLEEP", "0.25", #""night","count":30,"against":null"#],
                        ["ADIPOSITY", "0.2", #""day","count":90,"against":null"#]
                    ]
                case "STRESS_SCORE":
                    [["hrv", "null", #""day","count":1,"against":30"#], ["resting_hr", "null", #""day","count":1,"against":30"#]]
                case "STRAIN_SCORE":
                    [["workouts", "null", #""day","count":1,"against":28"#]]
                default:
                    [
                        ["rhr", "0.25", #""night","count":1,"against":30"#],
                        ["hrv", "0.25", #""night","count":1,"against":30"#],
                        ["sleep", "0.25", #""night","count":1,"against":null"#],
                        ["mood", "0.15", #""day","count":7,"against":null"#],
                        ["respiratory", "0.1", #""night","count":1,"against":30"#]
                    ]
                }
                let inputs = keys.map { #"{"key":"\#($0[0])","weight":\#($0[1]),"window":{"unit":\#($0[2])}}"# }.joined(separator: ",")
                let device = metric == "STRAIN_SCORE" && isDevice
                let criteria = device ? "[]" : isLoad(metric)
                    ? #"[{"range":{"min":0,"max":33},"band":"green"},{"range":{"min":34,"max":66},"band":"yellow"},{"range":{"min":67,"max":100},"band":"red"}]"#
                    : #"[{"range":{"min":70,"max":100},"band":"green"},{"range":{"min":50,"max":69},"band":"yellow"},{"range":{"min":0,"max":49},"band":"red"}]"#
                let origin = device ? "device" : isLoad(metric) ? "estimate" : "computed"
                let minimum = isLoad(metric) ? "null" : #"{"count":2,"of":5}"#
                return #"{"origin":"\#(origin)","inputs":[\#(inputs)],"criteria":\#(criteria),"minimum":\#(minimum),"standard":{"name":"HealthLog-Scores 1.50","url":"https://healthlog.dev/docs/scores"}}"#
            }
        }
    }
#endif
