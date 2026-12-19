import Foundation

/// Doses and medications the person records in the demonstration.
extension DemoWorld {
    // MARK: - Doses

    func intakeWrite(method: String, parts: [String], body: Object) -> DemoMode.Answer? {
        guard parts.count >= 3, parts[0] == "api", parts[1] == "medications" else { return nil }
        switch (method, parts.count) {
        case ("POST", 4) where parts[2] == "intake" && parts[3] == "bulk":
            return bulkIntake(body)
        case ("POST", 3) where parts[2] == "intake":
            return answerRow(body)
        case ("POST", 4) where parts[3] == "intake":
            return singleIntake(medicationID: parts[2], body: body)
        case ("PUT", 5) where parts[3] == "intake", ("PATCH", 5) where parts[3] == "intake":
            return answerRow(body.merging(["intakeId": parts[4]]) { old, _ in old }, medicationID: parts[2])
        case ("DELETE", 5) where parts[3] == "intake":
            let id = parts[4]
            withState { state in
                state.slotIntakes = state.slotIntakes.filter { $0.value["id"] as? String != id }
                state.rowIntakes[id] = nil
                state.extraIntakes.removeAll { $0["id"] as? String == id }
            }
            return Self.ok()
        default:
            return nil
        }
    }

    /// `POST /api/medications/intake/bulk`: each entry takes or skips one slot.
    private func bulkIntake(_ body: Object) -> DemoMode.Answer {
        let entries = (body["entries"] as? [Object]) ?? []
        let rows = fixtureTodayRows()
        var answers: [Object] = []
        for (index, entry) in entries.enumerated() {
            guard let medicationID = entry["medicationId"] as? String else { continue }
            let slot = Self.date(entry["forceSlotInstant"]) ?? Self.date(entry["scheduledFor"]) ?? .now
            let skipped = entry["skipped"] as? Bool ?? false
            let takenAt = skipped ? nil : (Self.date(entry["takenAt"]) ?? .now)
            let key = Self.slotKey(medicationID: medicationID, at: slot)
            let rowID = rows.first {
                $0["medicationId"] as? String == medicationID
                    && Self.date($0["scheduledAt"]).map { Self.slotKey(medicationID: medicationID, at: $0) } == key
            }?["id"] as? String ?? nextID("intake")
            let record = record(id: rowID, medicationID: medicationID, slot: slot, takenAt: takenAt)
            withState { $0.slotIntakes[key] = record }
            answers.append([
                "index": index, "status": "created", "id": rowID,
                "intake": ["id": rowID, "syncVersion": 1], "syncVersion": 1,
                "takenAt": takenAt.map(Self.stamp) ?? NSNull(), "takenVia": "APP",
                "slotInstant": Self.stamp(slot)
            ])
        }
        return Self.answer(["data": ["entries": answers], "error": NSNull()])
    }

    /// `POST /api/medications/{id}/intake`: a take on a slot when it names
    /// one, otherwise a dose on no slot.
    private func singleIntake(medicationID: String, body: Object) -> DemoMode.Answer {
        let skipped = body["skipped"] as? Bool ?? false
        let takenAt = skipped ? nil : (Self.date(body["takenAt"]) ?? .now)
        if let slot = Self.date(body["forceSlotInstant"]) ?? Self.date(body["scheduledFor"]),
           body["extraDose"] as? Bool != true
        {
            let key = Self.slotKey(medicationID: medicationID, at: slot)
            let rowID = fixtureTodayRows().first {
                $0["medicationId"] as? String == medicationID
                    && Self.date($0["scheduledAt"]).map { Self.slotKey(medicationID: medicationID, at: $0) } == key
            }?["id"] as? String ?? nextID("intake")
            let record = record(id: rowID, medicationID: medicationID, slot: slot, takenAt: takenAt)
            withState { $0.slotIntakes[key] = record }
            return Self.answer(wire(record, slot: slot))
        }
        let at = takenAt ?? .now
        let record = record(id: nextID("intake"), medicationID: medicationID, slot: at, takenAt: takenAt)
        withState { $0.extraIntakes.append(record) }
        return Self.answer(wire(record, slot: nil))
    }

    /// `POST /api/medications/intake` and `PUT .../intake/{id}`: a new answer
    /// to one dose row.
    private func answerRow(_ body: Object, medicationID known: String? = nil) -> DemoMode.Answer {
        let rowID = body["intakeId"] as? String ?? nextID("intake")
        let row = fixtureTodayRows().first { $0["id"] as? String == rowID }
        let medicationID = known ?? row?["medicationId"] as? String ?? ""
        let slot = Self.date(row?["scheduledAt"]) ?? .now
        let status = body["status"] as? String ?? "taken"
        let takenAt = status == "taken" ? (Self.date(body["takenAt"]) ?? .now) : nil
        var record = record(id: rowID, medicationID: medicationID, slot: slot, takenAt: takenAt)
        record["status"] = status
        withState { $0.rowIntakes[rowID] = record }
        return Self.answer(wire(record, slot: slot))
    }

    private func record(id: String, medicationID: String, slot: Date, takenAt: Date?) -> Object {
        [
            "id": id, "medicationId": medicationID, "scheduledAt": Self.stamp(slot),
            "takenAt": takenAt.map(Self.stamp) ?? NSNull(),
            "status": takenAt == nil ? "skipped" : "taken", "snoozedUntil": NSNull()
        ]
    }

    /// The raw row a write answers with (`MedicationIntakeWireDTO`).
    private func wire(_ record: Object, slot: Date?) -> Object {
        [
            "id": record["id"] ?? "", "medicationId": record["medicationId"] ?? "",
            "scheduledFor": record["scheduledAt"] ?? Self.stamp(.now), "takenAt": record["takenAt"] ?? NSNull(),
            "skipped": record["status"] as? String == "skipped", "snoozedUntil": NSNull(),
            "takenVia": "APP", "syncVersion": 1, "slotInstant": slot.map(Self.stamp) ?? NSNull()
        ]
    }

    /// Today's dose rows as the fixtures answer them.
    func fixtureTodayRows() -> [Object] {
        var parts = URLComponents(
            url: DemoMode.baseURL.appendingPathComponent("/api/medications/intake"),
            resolvingAgainstBaseURL: false
        )
        parts?.queryItems = [URLQueryItem(name: "scope", value: "today")]
        guard let url = parts?.url else { return [] }
        let json = Self.parse(FixtureRouter.answer(for: URLRequest(url: url)).body)
        let inner = (json as? Object)?["data"] ?? json
        return (inner as? [Object]) ?? []
    }

    func patchTodayIntakes(_ json: Any) -> Any {
        guard let rows = json as? [Object] else { return json }
        let (slots, answered, extras) = withState { ($0.slotIntakes, $0.rowIntakes, $0.extraIntakes) }
        guard !slots.isEmpty || !answered.isEmpty || !extras.isEmpty else { return json }
        let patched = rows.map { row -> Object in
            let id = row["id"] as? String ?? ""
            if let answer = answered[id] { return row.merging(answer) { _, new in new } }
            guard let medicationID = row["medicationId"] as? String, let at = Self.date(row["scheduledAt"]),
                  let take = slots[Self.slotKey(medicationID: medicationID, at: at)] else { return row }
            return row.merging(take) { _, new in new }
        }
        let today = Calendar.current.startOfDay(for: .now)
        return patched + extras.filter { (Self.date($0["scheduledAt"]) ?? .distantPast) >= today }
    }

    /// The start page counts today's doses from the same rows.
    func patchSummary(_ json: Any) -> Any {
        guard var summary = json as? Object, summary["compliance"] != nil else { return json }
        guard let rows = patchTodayIntakes(fixtureTodayRows()) as? [Object] else { return json }
        let scheduled = rows.count { ($0["id"] as? String)?.hasPrefix("demo-intake") != true }
        summary["compliance"] = [
            "scheduledToday": scheduled,
            "takenToday": min(scheduled, rows.count { $0["status"] as? String == "taken" })
        ]
        return summary
    }

    // MARK: - Medications

    func medicationWrite(method: String, parts: [String], body: Object) -> DemoMode.Answer? {
        guard parts.count >= 2, parts.count <= 3, parts[0] == "api", parts[1] == "medications" else { return nil }
        // Only a medication's own id; `layout`, `intake` and the like are
        // other routes.
        if parts.count == 3, !(parts[2].hasPrefix("mkshot-med-") || parts[2].hasPrefix("demo-med-")) { return nil }
        switch (method, parts.count) {
        case ("POST", 2):
            var row: Object = [
                "active": true, "notificationsEnabled": true, "deliveryForm": "ORAL",
                "createdAt": Self.stamp(.now), "lastTakenAt": NSNull(), "todayEventCount": 0,
                "schedules": [Any]()
            ]
            row.merge(body.filter { !($0.value is NSNull) }) { _, new in new }
            row["id"] = nextID("med")
            withState { $0.medications.append(row) }
            return Self.answer(row, status: 201)
        case ("PUT", 3), ("PATCH", 3):
            let id = parts[2]
            withState { state in
                if let index = state.medications.firstIndex(where: { $0["id"] as? String == id }) {
                    state.medications[index].merge(body) { _, new in new }
                } else {
                    state.medicationEdits[id, default: [:]].merge(body) { _, new in new }
                }
            }
            return Self.answer(medication(id) ?? body.merging(["id": id]) { old, _ in old })
        case ("DELETE", 3):
            let id = parts[2]
            withState { state in
                state.medications.removeAll { $0["id"] as? String == id }
                state.deletedMedications.insert(id)
            }
            return Self.ok()
        default:
            return nil
        }
    }

    /// One medication as the list now shows it.
    private func medication(_ id: String) -> Object? {
        guard let url = URL(string: DemoMode.baseURL.absoluteString + "/api/medications") else { return nil }
        let json = Self.parse(FixtureRouter.answer(for: URLRequest(url: url)).body).map { patchMedicationList($0) }
        return (json as? [Object])?.first { $0["id"] as? String == id }
    }

    func patchMedicationList(_ json: Any) -> Any {
        guard let rows = json as? [Object] else { return json }
        let (created, edits, deleted) = withState { ($0.medications, $0.medicationEdits, $0.deletedMedications) }
        let doses = patchTodayIntakes(fixtureTodayRows()) as? [Object] ?? []
        return (rows + created).compactMap { row -> Object? in
            guard let id = row["id"] as? String, !deleted.contains(id) else { return nil }
            var merged = edits[id].map { row.merging($0) { _, new in new } } ?? row
            let mine = doses.filter { $0["medicationId"] as? String == id && $0["status"] as? String == "taken" }
            if let last = mine.compactMap({ Self.date($0["takenAt"]) }).max() {
                let previous = Self.date(merged["lastTakenAt"]) ?? .distantPast
                if last > previous { merged["lastTakenAt"] = Self.stamp(last) }
                merged["todayEventCount"] = mine.count
            }
            return merged
        }
    }

    func patchSingleMedication(_ json: Any, id: String) -> Any {
        guard json is Object else { return json }
        return medication(id) ?? json
    }
}

// MARK: - The start page's asks

extension DemoWorld {
    /// `POST /api/daily/digest/dismiss`: "Later" on an ask, for the rest of
    /// the demo.
    func digestWrite(method: String, path: String, body: Object) -> DemoMode.Answer? {
        guard method == "POST", path == "/api/daily/digest/dismiss" else { return nil }
        if let key = body["itemKey"] as? String {
            withState { _ = $0.dismissedAsks.insert(key) }
        }
        return Self.answer(["data": ["ok": true], "error": NSNull()])
    }

    /// The asks without the ones set aside or already answered (a dose the
    /// person took or skipped), and today's dose count from today's rows.
    func patchDigest(_ json: Any) -> Any {
        guard var digest = json as? Object else { return json }
        let (dismissed, slots) = withState { ($0.dismissedAsks, $0.slotIntakes) }
        let rows = (patchTodayIntakes(fixtureTodayRows()) as? [Object]) ?? []
        let answeredMedications = Set(slots.values.compactMap { $0["medicationId"] as? String })
        if let asks = digest["asks"] as? [Object] {
            digest["asks"] = asks.filter { ask in
                let intents = ((ask["actions"] as? [Object]) ?? []).compactMap { $0["intent"] as? String }
                if intents.contains(where: { intent in dismissed.contains { intent.hasSuffix($0) } }) { return false }
                // No integration to reconnect in a demo: the ask would lead
                // to a sign-in at a provider that cannot answer.
                if ask["kind"] as? String == "sync_issue" { return false }
                guard ask["kind"] as? String == "dose_window" else { return true }
                let named = rows.compactMap { $0["medicationId"] as? String }.filter {
                    ($0 as NSString).contains("naproxen") && answeredMedications.contains($0)
                }
                return named.isEmpty
            }
        }
        let taken = rows.count { $0["status"] as? String == "taken" }
        let scheduled = rows.count { ($0["id"] as? String)?.hasPrefix("demo-intake") != true }
        if var today = digest["today"] as? [Object],
           let index = today.firstIndex(where: { $0["kind"] as? String == "medication" })
        {
            today[index]["value"] = AppLanguage.current.pick(
                de: "\(taken) von \(scheduled) genommen", en: "\(taken) of \(scheduled) taken",
                nl: "\(taken) van \(scheduled) ingenomen", ko: "\(scheduled)개 중 \(taken)개 복용",
                es: "\(taken) de \(scheduled) tomadas", ru: "Принято: \(taken) из \(scheduled)"
            )
            digest["today"] = today
        }
        return digest
    }
}
