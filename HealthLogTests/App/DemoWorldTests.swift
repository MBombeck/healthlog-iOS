// Needs the app target's fixture world.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **What the reviewer records stays for the demo session.**
    ///
    /// Each case writes through the demo's own server (the responder the
    /// network guard calls), reads the same thing back the way the app
    /// reloads it, and finds the change; undo and delete take it back out.
    /// Then the words: an English demo serves no German fixture text.
    ///
    /// `.serialized`: the demo switch lives in `.standard` defaults and the
    /// session state is shared.
    @Suite("Demonstration mode: session writes and language", .serialized)
    struct DemoWorldTests {
        init() {
            DemoSession.install()
            DemoMode.setActive(true)
            DemoWorld.shared.reset()
        }

        // MARK: - Measurements

        @Test("a logged weight is in the list and the chart after a reload, and gone after delete")
        func weightStays() throws {
            defer { Self.finish() }
            let created = try Self.object(Self.send("POST", "/api/measurements", [
                "type": "WEIGHT", "value": 70.1, "unit": "kg", "measuredAt": Self.now
            ]))
            let id = try #require(created["id"] as? String)

            let list = try Self.rows(Self.send("GET", "/api/measurements?type=WEIGHT&limit=50"), key: "measurements")
            #expect(list.first?["id"] as? String == id, "the new reading leads the list")
            #expect(list.first?["value"] as? Double == 70.1)
            let series = try Self.object(Self.send("GET", "/api/measurements/series?kind=weight&days=30"))
            #expect((series["points"] as? [[String: Any]])?.contains { $0["id"] as? String == id } == true)

            _ = try Self.send("DELETE", "/api/measurements/\(id)")
            let after = try Self.rows(Self.send("GET", "/api/measurements?type=WEIGHT&limit=50"), key: "measurements")
            #expect(!after.contains { $0["id"] as? String == id })
        }

        @Test("a blood pressure pair shows as one point with both values")
        func bloodPressureStays() throws {
            defer { Self.finish() }
            let at = Self.now
            _ = try Self.send("POST", "/api/measurements", ["type": "BLOOD_PRESSURE_SYS", "value": 131.0, "measuredAt": at])
            _ = try Self.send("POST", "/api/measurements", ["type": "BLOOD_PRESSURE_DIA", "value": 84.0, "measuredAt": at])

            let series = try Self.object(Self.send("GET", "/api/measurements/series?kind=bloodPressure&days=30"))
            let point = (series["points"] as? [[String: Any]])?.first { $0["at"] as? String == at }
            #expect(point?["value"] as? Double == 131)
            #expect(point?["secondary"] as? Double == 84)
            let dia = try Self.rows(Self.send("GET", "/api/measurements?type=BLOOD_PRESSURE_DIA"), key: "measurements")
            #expect(dia.first?["value"] as? Double == 84)
        }

        @Test("a fixture reading the person edits or deletes stays edited or deleted")
        func fixtureReadingEdits() throws {
            defer { Self.finish() }
            let rows = try Self.rows(Self.send("GET", "/api/measurements?type=PULSE"), key: "measurements")
            let first = try #require(rows.first?["id"] as? String)
            let second = try #require(rows.dropFirst().first?["id"] as? String)

            _ = try Self.send("PUT", "/api/measurements/\(first)", ["value": 99.0])
            _ = try Self.send("DELETE", "/api/measurements/\(second)")

            let after = try Self.rows(Self.send("GET", "/api/measurements?type=PULSE"), key: "measurements")
            #expect(after.first { $0["id"] as? String == first }?["value"] as? Double == 99)
            #expect(!after.contains { $0["id"] as? String == second })
        }

        // MARK: - Mood

        @Test("a logged mood is in the history after a reload, and gone after delete")
        func moodStays() throws {
            defer { Self.finish() }
            let saved = try Self.object(Self.send("POST", "/api/mood-entries", [
                "id": "local-1", "mood": "SEHR_GUT", "tags": [String](), "moodLoggedAt": Self.now
            ]))
            let id = try #require(saved["id"] as? String)
            #expect(id.hasPrefix("demo-mood-"))

            let entries = try Self.rows(Self.send("GET", "/api/mood-entries"), key: "entries")
            #expect(entries.first?["mood"] as? String == "SEHR_GUT")

            _ = try Self.send("DELETE", "/api/mood-entries/\(id)")
            #expect(try Self.rows(Self.send("GET", "/api/mood-entries"), key: "entries").isEmpty)
        }

        // MARK: - Doses

        @Test("a dose taken from the card reads taken after a reload, counts on the start page, and undo opens it again")
        func doseStays() throws {
            defer { Self.finish() }
            let rows = try Self.array(Self.send("GET", "/api/medications/intake?scope=today"))
            let open = try #require(rows.first { $0["status"] as? String == "pending" }, "an open dose today")
            let medication = try #require(open["medicationId"] as? String)
            let slot = try #require(open["scheduledAt"] as? String)
            let takenBefore = try Self.takenToday()

            let answer = try Self.object(Self.send("POST", "/api/medications/intake/bulk", ["entries": [[
                "medicationId": medication, "scheduledFor": slot, "takenAt": Self.now, "skipped": false
            ]]]))
            let entry = try #require((answer["entries"] as? [[String: Any]])?.first)
            let rowID = try #require(entry["id"] as? String)
            #expect(entry["status"] as? String == "created")

            let after = try Self.array(Self.send("GET", "/api/medications/intake?scope=today"))
            #expect(after.first { $0["id"] as? String == rowID }?["status"] as? String == "taken")
            #expect(try Self.takenToday() == takenBefore + 1)
            let list = try Self.array(Self.send("GET", "/api/medications"))
            #expect(list.first { $0["id"] as? String == medication }?["lastTakenAt"] is String)

            _ = try Self.send("DELETE", "/api/medications/\(medication)/intake/\(rowID)")
            let undone = try Self.array(Self.send("GET", "/api/medications/intake?scope=today"))
            #expect(undone.first { $0["id"] as? String == rowID }?["status"] as? String == "pending")
            #expect(try Self.takenToday() == takenBefore)
        }

        @Test("an extra dose shows among today's doses")
        func extraDoseStays() throws {
            defer { Self.finish() }
            let list = try Self.array(Self.send("GET", "/api/medications"))
            let medication = try #require(list.first?["id"] as? String)
            let wire = try Self.object(Self.send("POST", "/api/medications/\(medication)/intake", [
                "takenAt": Self.now, "skipped": false, "extraDose": true
            ]))
            let id = try #require(wire["id"] as? String)
            let today = try Self.array(Self.send("GET", "/api/medications/intake?scope=today"))
            #expect(today.first { $0["id"] as? String == id }?["status"] as? String == "taken")
        }

        @Test("an ask set aside or a dose taken from the start page stays answered after a reload")
        func startPageAsksStayAnswered() throws {
            defer { Self.finish() }
            let asks = try Self.rows(Self.send("GET", "/api/daily/digest"), key: "asks")
            let checkup = try #require(asks.first { $0["kind"] as? String == "preventive_care" })
            let later = try #require((checkup["actions"] as? [[String: Any]])?
                .compactMap { $0["intent"] as? String }.first { $0.hasPrefix("ask.later:") })
            _ = try Self.send("POST", "/api/daily/digest/dismiss", ["itemKey": String(later.dropFirst("ask.later:".count))])

            let rows = try Self.array(Self.send("GET", "/api/medications/intake?scope=today"))
            let naproxen = try #require(rows.last { ($0["medicationId"] as? String)?.contains("naproxen") == true })
            _ = try Self.send("POST", "/api/medications/intake/bulk", ["entries": [[
                "medicationId": naproxen["medicationId"] ?? "", "scheduledFor": naproxen["scheduledAt"] ?? "",
                "takenAt": Self.now, "skipped": false
            ]]])

            let after = try Self.rows(Self.send("GET", "/api/daily/digest"), key: "asks")
            #expect(!after.contains { $0["kind"] as? String == "preventive_care" })
            #expect(!after.contains { $0["kind"] as? String == "dose_window" })
            #expect(!after.contains { $0["kind"] as? String == "sync_issue" }, "no reconnect ask in the demo")
        }

        // MARK: - Medications

        @Test("a new medication and an edit are in the list after a reload")
        func medicationStays() throws {
            defer { Self.finish() }
            let created = try Self.object(Self.send("POST", "/api/medications", [
                "name": "Metformin", "dose": "500 mg",
                "schedules": [["windowStart": "08:00", "timesOfDay": ["08:00"], "scheduleType": "SCHEDULED"]]
            ]))
            let id = try #require(created["id"] as? String)
            var list = try Self.array(Self.send("GET", "/api/medications"))
            #expect(list.first { $0["id"] as? String == id }?["name"] as? String == "Metformin")

            let fixture = try #require(list.first { ($0["id"] as? String)?.hasPrefix("mkshot-") == true }?["id"] as? String)
            _ = try Self.send("PUT", "/api/medications/\(fixture)", ["dose": "20 mg"])
            list = try Self.array(Self.send("GET", "/api/medications"))
            #expect(list.first { $0["id"] as? String == fixture }?["dose"] as? String == "20 mg")
            let single = try Self.object(Self.send("GET", "/api/medications/\(fixture)"))
            #expect(single["dose"] as? String == "20 mg")
        }

        // MARK: - Symptoms

        @Test("a logged symptom is in the list after a reload, and gone after delete")
        func symptomStays() throws {
            defer { Self.finish() }
            let definitions = try Self.object(Self.send("GET", "/api/symptoms/definitions"))
            let definition = try #require((definitions["definitions"] as? [[String: Any]])?.first?["id"] as? String)
            let event = try Self.object(Self.send("POST", "/api/symptoms/events", [
                "definitionId": definition, "occurredAt": Self.now, "intensity": 6
            ]))
            let id = try #require(event["id"] as? String)

            let events = try Self.rows(Self.send("GET", "/api/symptoms/events"), key: "events")
            #expect(events.first?["id"] as? String == id)
            _ = try Self.send("DELETE", "/api/symptoms/events/\(id)")
            #expect(try !Self.rows(Self.send("GET", "/api/symptoms/events"), key: "events").contains { $0["id"] as? String == id })
        }

        @Test("ending the demo forgets every write")
        func resetForgets() throws {
            defer { Self.finish() }
            _ = try Self.send("POST", "/api/measurements", ["type": "WEIGHT", "value": 55.5, "measuredAt": Self.now])
            DemoWorld.shared.reset()
            let list = try Self.rows(Self.send("GET", "/api/measurements?type=WEIGHT&limit=5"), key: "measurements")
            #expect(!list.contains { $0["value"] as? Double == 55.5 })
        }

        @Test("the daily briefing answers with a prepared text")
        func briefingAnswers() throws {
            defer { Self.finish() }
            let read = try Self.object(Self.send("GET", "/api/insights/generate"))
            let insights = try #require(read["insights"] as? [String: Any])
            #expect((insights["dailyBriefing"] as? [String: Any])?["paragraph"] is String)
            let generated = try Self.object(Self.send("POST", "/api/insights/generate", ["force": true]))
            #expect(generated["insights"] is [String: Any])
        }

        // MARK: - Features and words

        @Test("the demo names the server 1.50 keys of the start page, the scores, imaging and workouts")
        func featureKeys() throws {
            defer { Self.finish() }
            let version = try Self.object(Self.send("GET", "/api/version"))
            let features = try #require(version["features"] as? [String])
            for key in ["daily.asks", "daily.morning", "insights.score-detail-v2", "records.imaging", "workouts.list-vocabulary"] {
                #expect(features.contains(key))
            }
            // Every key is one the app knows.
            #expect(features.allSatisfy { ServerFeatureKey(rawValue: $0) != nil })
        }

        @Test("the demo has visits: one booked with a checklist, a done one with its outcome, a cancelled one")
        func visits() throws {
            defer { Self.finish() }
            let list = try JSONDecoder.hlDefault.decode(VisitList.self, from: JSONSerialization.data(
                withJSONObject: Self.object(Self.send("GET", "/api/encounters"))
            ))
            #expect(list.upcoming.map(\.status) == ["PLANNED"])
            #expect(list.past.compactMap(\.status) == ["DONE", "CANCELLED"])
            #expect(list.upcoming.allSatisfy { $0.occurredAt > .now })
            #expect(list.past.allSatisfy { $0.occurredAt < .now })
            #expect(list.upcoming.first?.reason?.contains("\n") == true, "the checklist keeps its lines")
            #expect(list.past.first?.outcome?.contains("\n") == true)
            // The Vorsorge section asks for booked visits only, as the server filters.
            let planned = try Self.object(Self.send("GET", "/api/encounters?status=PLANNED"))
            #expect((planned["upcoming"] as? [Any])?.count == 1)
            #expect((planned["past"] as? [Any])?.isEmpty == true)
        }

        @Test("the demo has three vaccinations, newest first, the flu shot with lot, batch expiry and practice")
        func vaccinations() throws {
            defer { Self.finish() }
            let list = try JSONDecoder.hlDefault.decode(VaccinationList.self, from: JSONSerialization.data(
                withJSONObject: Self.object(Self.send("GET", "/api/vaccinations"))
            ))
            #expect(list.vaccinations.map(\.antigenSlug) == ["influenza", "covid-19", "tdap"])
            let flu = try #require(list.vaccinations.first)
            #expect(flu.lotNumber == "FL4821")
            #expect(flu.lotExpiry != nil)
            #expect(flu.lotExpiryKey == VaccinationLotExpiry.defaultKey)
            #expect(flu.practitioner?.displayName != nil)
            #expect(list.vaccinations.allSatisfy { ($0.dayKey ?? "9999") <= CalendarDate.key(forPicked: .now) })
            #expect(list.vaccinations.dropFirst().allSatisfy { $0.lotExpiry == nil })
        }

        @Test("an English demo serves no German fixture text")
        func englishHasNoGerman() {
            defer { Self.finish() }
            let routes = [
                "/api/dashboard/summary", "/api/daily/digest", "/api/daily/morning", "/api/dashboard/snapshot",
                "/api/measurement-reminders", "/api/medications", "/api/medications/intake?scope=today",
                "/api/insights/scores?metrics=READINESS,SLEEP_SCORE,RECOVERY_SCORE,STRAIN_SCORE,STRESS_SCORE",
                "/api/insights/score/READINESS", "/api/insights/score/SLEEP_SCORE", "/api/symptoms/definitions",
                "/api/imaging", "/api/workouts", "/api/insights/correlations", "/api/insights/comprehensive",
                "/api/nutrients", "/api/auth/me", "/api/user/profile", "/api/timeline", "/api/encounters", "/api/vaccinations"
            ]
            let german = ["ä", "ö", "ü", "ß", "Ä", "Ö", "Ü", " und ", " deine", " dein ", "Taillenumfang", "Vorsorge", "fällig"]
            AppLanguage.$pinned.withValue(.en) {
                for route in routes {
                    guard let body = try? Self.send("GET", route), let text = String(data: body, encoding: .utf8) else { continue }
                    for word in german {
                        #expect(!text.contains(word), "\(route) carries German (\(word)): \(text.prefix(300))")
                    }
                }
            }
        }

        // MARK: - Helpers

        private static var now: String {
            DemoWorld.stamp(.now)
        }

        private static func finish() {
            DemoWorld.shared.reset()
            DemoMode.setActive(false)
        }

        /// One request to the demo's server, the way the guard hands it over.
        private static func send(_ method: String, _ path: String, _ body: [String: Any]? = nil) throws -> Data {
            let url = try #require(URL(string: DemoMode.baseURL.absoluteString + path))
            var request = URLRequest(url: url)
            request.httpMethod = method
            if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            let responder = try #require(DemoMode.responder)
            let answer = responder(request)
            #expect((200 ..< 300).contains(answer.status), "\(method) \(path) answered \(answer.status)")
            return answer.body
        }

        private static func unwrapped(_ data: Data) throws -> Any {
            let json = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            if let envelope = json as? [String: Any], let inner = envelope["data"], !(inner is NSNull) { return inner }
            return json
        }

        private static func object(_ data: Data) throws -> [String: Any] {
            try #require(unwrapped(data) as? [String: Any])
        }

        private static func array(_ data: Data) throws -> [[String: Any]] {
            try #require(unwrapped(data) as? [[String: Any]])
        }

        private static func rows(_ data: Data, key: String) throws -> [[String: Any]] {
            try #require(object(data)[key] as? [[String: Any]])
        }

        private static func takenToday() throws -> Int {
            let summary = try object(send("GET", "/api/dashboard/summary"))
            return try #require((summary["compliance"] as? [String: Any])?["takenToday"] as? Int)
        }
    }
#endif
