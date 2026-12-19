import Foundation

extension FixtureSwitches {
    /// **iOS 1.4 B2-b.** `-uitest-area-meds` — the medications-and-mood
    /// overlay of the QA sweep. Only `QASweepScreenshotsTest` passes it, and
    /// only together with `-uitest-marketing`, whose table consults it first.
    static let areaMedsOverlayArgument = "-uitest-area-meds"

    static var isAreaMedsOverlayActive: Bool {
        FixtureSwitches.arguments.contains(areaMedsOverlayArgument)
    }
}

/// **iOS 1.4 B2-b — data for the screens the marketing world leaves empty.**
///
/// The marketing overlay serves three medications and nothing about mood or
/// mental health, so the mood cards and the check-in history never render
/// and no medication is kept as a record. This overlay adds exactly that: a
/// fourth medication with intake tracking off, thirty days of mood entries
/// with a few tags, the server's mood relations (influence, better days,
/// factor crosstab, stability, patterns) and two PHQ-9 results. Everything
/// is invented and deliberately unremarkable; no value of any real person
/// appears here. The cycle and illness routes come from
/// ``AreaCycleFixtures`` and ``AreaIllnessFixtures``. `nil` for every other
/// route, so the marketing and shared tables answer unchanged.
enum AreaMedsFixtures {
    static let recordOnlyMedicationID = "area-med-metformin"

    static func response(
        forPath path: String,
        method: String,
        query: [URLQueryItem] = []
    ) -> (status: Int, body: Data)? {
        // Single reads with `related`, only under `-uitest-related`;
        // MED-PLUS — the course routes, only under `-uitest-med-plus`.
        if let related = RelatedFixtures.response(forPath: path, method: method)
            ?? MedPlusFixtures.response(forPath: path, method: method) { return related }
        // A supplement and the nutrient split, only under `-uitest-supp`;
        // SUPP-EDIT — the catalogue, the composition PUT and a label read, only under `-uitest-supp-edit`.
        if let supp = SuppEditFixtures.response(forPath: path, method: method)
            ?? SuppFixtures.response(forPath: path, method: method, query: query) { return supp }
        // Symptoms filed against the episodes, only under `-uitest-symptom`.
        if let cycleOrSymptom = SymptomFixtures.response(forPath: path, method: method, query: query)
            ?? AreaCycleFixtures.response(forPath: path, method: method) { return cycleOrSymptom }
        if let illness = AreaIllnessFixtures.response(forPath: path, method: method, query: query) { return illness }
        // The per-medication routes and the notification settings.
        if let detail = AreaMedsDetailFixtures.response(forPath: path, method: method, query: query) { return detail }
        // And the single read behind "Related": the list's row.
        if let other = AreaNotificationsFixtures.response(forPath: path, method: method)
            ?? (method == "GET" ? singleMedication(forPath: path) : nil) { return other }
        return switch (method, path) {
        case ("GET", "/api/medications"):
            medications()
        case ("GET", "/api/mood-entries"):
            ok(moodEntriesJSON)
        case ("GET", "/api/mood/insights"):
            ok(moodInsightsJSON)
        default:
            mentalHealth(forPath: path, method: method, query: query)
        }
    }

    /// The check-in's routes: the history with its trend, the submit, and
    /// the preventive-care reminder that dates the next PHQ-9.
    private static func mentalHealth(
        forPath path: String,
        method: String,
        query: [URLQueryItem]
    ) -> (status: Int, body: Data)? {
        switch (method, path) {
        case ("GET", "/api/mental-health/assessments"):
            // The server filters by instrument; all results are PHQ-9.
            ok(query.contains { $0.name == "instrument" && $0.value != "PHQ9" }
                ? #"{"assessments":[]}"# : assessmentsJSON)
        case ("POST", "/api/mental-health/assessments"):
            ok(createAssessmentJSON)
        case ("GET", "/api/measurement-reminders"):
            (200, Data(screeningRemindersJSON.utf8))
        default:
            nil
        }
    }

    private static func ok(_ json: String) -> (Int, Data) {
        (200, Data(json.utf8))
    }

    /// The marketing world's three medications plus one kept as a record.
    /// Trulicity carries its treatment class here, so its detail shows the
    /// GLP-1 sections (the marketing world leaves the class out).
    /// "Letzte Einnahme" and today's count come with the marketing rows,
    /// from the same invented history the detail reads.
    private static func medications() -> (Int, Data)? {
        let marketing = Data(MarketingFixtures.medicationsJSON.utf8)
        let extra = Data(recordOnlyJSON.utf8)
        guard let list = (try? JSONSerialization.jsonObject(with: marketing)) as? [[String: Any]],
              let recordOnly = (try? JSONSerialization.jsonObject(with: extra)) as? [String: Any] else { return nil }
        let classed = list.map { row -> [String: Any] in
            guard row["name"] as? String == "Trulicity" else { return MedPlusFixtures.decorate(row) }
            return row.merging(["treatmentClass": "GLP1"]) { _, new in new }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: classed + [recordOnly] + SuppFixtures.listRows) else { return nil }
        return (200, data)
    }

    /// `GET /api/medications/{id}` for a row of ``medications()``.
    private static func singleMedication(forPath path: String) -> (Int, Data)? {
        let prefix = "/api/medications/"
        let id = String(path.dropFirst(prefix.count))
        guard path.hasPrefix(prefix), !id.isEmpty, !id.contains("/"),
              let list = medications().flatMap({ try? JSONSerialization.jsonObject(with: $0.1) as? [[String: Any]] }),
              let row = list.first(where: { $0["id"] as? String == id }),
              let data = try? JSONSerialization.data(withJSONObject: row) else { return nil }
        return (200, data)
    }

    private static let recordOnlyJSON = """
    { "id": "\(recordOnlyMedicationID)", "name": "Metformin", "dose": "500 mg",
      "active": true, "notificationsEnabled": false, "deliveryForm": "ORAL",
      "trackIntake": false, "createdAt": "2026-02-01T08:00:00.000Z",
      "schedules": [
        { "windowStart": "08:00", "timesOfDay": ["08:00", "20:00"], "scheduleType": "SCHEDULED" }
      ] }
    """

    // MARK: - Mood

    /// Thirty days, one entry a day at 20:00 local, a calm wave between
    /// "okay" and "great" with a workout tag on every third day. The newest
    /// is the last evening already past, never one later today.
    static var moodEntriesJSON: String {
        let iso = ISO8601DateFormatter()
        let levels = ["GUT", "OKAY", "SUPER_GUT", "GUT", "GUT", "OKAY", "SCHLECHT"]
        let calendar = Calendar.current
        let tonight = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: .now) ?? .now
        let evening = tonight <= .now ? tonight : calendar.date(byAdding: .day, value: -1, to: tonight) ?? tonight
        let rows = (0 ..< 30).map { offset -> String in
            let day = calendar.date(byAdding: .day, value: -offset, to: evening) ?? evening
            let tags = offset % 3 == 0 ? #"["worked_out"]"# : "[]"
            return """
            {"id":"area-mood-\(offset)","mood":"\(levels[offset % levels.count])",\
            "tags":[],"tagKeys":\(tags),"moodLoggedAt":"\(iso.string(from: day))"}
            """
        }
        return #"{"entries":[\#(rows.joined(separator: ","))],"meta":{"total":30}}"#
    }

    static let moodInsightsJSON = """
    {
      "stability": {"score": 72, "stdDev": 0.7, "band": "steady", "days": 28},
      "stabilityWindowDays": 30,
      "tagInfluence": {
        "flat": [],
        "structured": [
          {"tag": "worked_out", "labelKey": "mood.tag.workedOut", "categoryKey": "health",
           "icon": "Dumbbell", "withDays": 10, "withoutDays": 20, "withAvg": 4.4,
           "withoutAvg": 3.5, "delta": 0.9, "pValue": 0.01, "confidence": "high"},
          {"tag": "alcohol", "labelKey": "mood.tag.alcohol", "categoryKey": "health",
           "icon": "Wine", "withDays": 6, "withoutDays": 24, "withAvg": 3.2,
           "withoutAvg": 3.8, "delta": -0.6, "pValue": 0.04, "confidence": "low"}
        ]
      },
      "betterDays": [
        {"source": "tag", "key": "worked_out", "labelKey": "mood.tag.workedOut",
         "categoryKey": "health", "icon": "Dumbbell", "direction": "up", "n": 10,
         "confidence": "high", "delta": 0.9, "r": null},
        {"source": "metric", "key": "sleep", "labelKey": null, "categoryKey": null,
         "icon": null, "direction": "up", "n": 28, "confidence": "medium",
         "delta": null, "r": 0.31}
      ],
      "factorCrosstab": [
        {"factor": "factor_work", "labelKey": "mood.tag.factorWork", "categoryKey": "factors",
         "icon": "Briefcase", "inverse": false, "metricKey": "sleepDuration", "display": "hours",
         "mode": "sameDay", "lowDays": 9, "highDays": 12, "lowAvg": 6.4, "highAvg": 7.3,
         "delta": -0.9, "pValue": 0.02, "qValue": 0.04, "confidence": "medium"}
      ],
      "patterns": [
        { "id": "weekend", "kind": "weekend", "strength": "moderate", "direction": "higher",
          "values": { "subject": 3.9, "comparison": 3.5, "delta": 0.4 },
          "sampleSize": { "subject": 8, "comparison": 22 } },
        { "id": "best_weekday", "kind": "best_weekday", "strength": "weak", "direction": "higher",
          "values": { "subject": 4.1, "comparison": 3.5, "delta": 0.6, "weekday": 5 },
          "sampleSize": { "subject": 4, "comparison": 26 } }
      ]
    }
    """

    // MARK: - Mental health

    /// Three PHQ-9 results a month apart, all below the action threshold,
    /// with the server's trend over them (`trends`, server 1.44): the latest
    /// is the one the sweep's check-in submits, so its result page shows the
    /// change line and the score trend ending on it.
    static let assessmentsJSON = """
    {
      "assessments": [
        {"id": "area-mh-3", "instrument": "PHQ9", "locale": "de", "version": "1",
         "totalScore": 7, "severityBand": "mild", "item9Flagged": false,
         "crisisShownAt": null, "takenAt": "2026-11-01T08:00:00Z", "createdAt": "2026-11-01T08:00:00Z"},
        {"id": "area-mh-2", "instrument": "PHQ9", "locale": "de", "version": "1",
         "totalScore": 4, "severityBand": "minimal", "item9Flagged": false,
         "crisisShownAt": null, "takenAt": "2026-10-01T08:00:00Z", "createdAt": "2026-10-01T08:00:00Z"},
        {"id": "area-mh-1", "instrument": "PHQ9", "locale": "de", "version": "1",
         "totalScore": 9, "severityBand": "mild", "item9Flagged": false,
         "crisisShownAt": null, "takenAt": "2026-09-01T08:00:00Z", "createdAt": "2026-09-01T08:00:00Z"}
      ],
      "trends": [
        {"instrument": "PHQ9", "n": 3, "threshold": 5, "higherIsBetter": false,
         "first": {"score": 9, "takenAt": "2026-09-01T08:00:00.000Z"},
         "previous": {"score": 4, "takenAt": "2026-10-01T08:00:00.000Z"},
         "latest": {"score": 7, "takenAt": "2026-11-01T08:00:00.000Z"},
         "changeFromPrevious": 3, "changeFromFirst": -2,
         "sincePrevious": "within_threshold", "sinceFirst": "within_threshold"}
      ]
    }
    """

    /// What the server answers to the sweep's check-in: the latest row above.
    static let createAssessmentJSON = """
    {
      "assessment": {"id": "area-mh-3", "instrument": "PHQ9", "locale": "de", "version": "1",
        "totalScore": 7, "severityBand": "mild", "item9Flagged": false,
        "crisisShownAt": null, "takenAt": "2026-11-01T08:00:00Z", "createdAt": "2026-11-01T08:00:00Z"},
      "actionThreshold": 10,
      "crisis": null
    }
    """

    /// One preventive-care reminder for the PHQ-9 every 28 days, due in twelve
    /// days, so the overview card shows "Nächste Fälligkeit" and the other
    /// cards show none. Not due today, so Home's hint stays as it was.
    static var screeningRemindersJSON: String {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: 12, to: calendar.startOfDay(for: .now)) ?? .now
        let due = (calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? day)
            .formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        return """
        [{"id":"area-phq9-checkup","label":"","measurementType":"PHQ9_SCORE",\
        "intervalDays":28,"rrule":null,"anchorDate":null,"endsOn":null,"origin":"VORSORGE","notifyHour":9,\
        "location":null,"nextDueAt":"\(due)","lastSatisfiedAt":"2026-11-01T08:00:00.000Z",\
        "snoozedUntil":null,"lastSkippedAt":null,"skipCount":0,"enabled":true}]
        """
    }
}
