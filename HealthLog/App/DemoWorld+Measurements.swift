import Foundation

/// Readings and moods the person logs in the demonstration.
extension DemoWorld {
    /// The series kind of a stored measurement type (the sweep's six pages).
    static let seriesKinds: [String: String] = [
        "WEIGHT": "weight",
        "BLOOD_PRESSURE_SYS": "bloodPressure",
        "PULSE": "pulse",
        "BLOOD_GLUCOSE": "glucose",
        "OXYGEN_SATURATION": "oxygenSaturation",
        "SLEEP_DURATION": "sleep"
    ]

    // MARK: - Measurements

    func measurementWrite(method: String, parts: [String], body: Object) -> DemoMode.Answer? {
        guard parts.count >= 2, parts[0] == "api", parts[1] == "measurements" else { return nil }
        switch (method, parts.count) {
        case ("POST", 2):
            let now = Self.stamp(.now)
            var row: Object = [
                "id": nextID("m"), "userId": FixtureSwitches.seededUserID, "unit": NSNull(), "notes": NSNull(),
                "glucoseContext": NSNull(), "externalId": NSNull(), "source": "MANUAL",
                "measuredAt": now, "createdAt": now, "updatedAt": now
            ]
            row.merge(body.filter { !($0.value is NSNull) }) { _, new in new }
            withState { $0.measurements.insert(row, at: 0) }
            return Self.answer(row, status: 201)
        case ("PUT", 3), ("PATCH", 3):
            let id = parts[2]
            let row = withState { state -> Object in
                if let index = state.measurements.firstIndex(where: { $0["id"] as? String == id }) {
                    state.measurements[index].merge(body) { _, new in new }
                    state.measurements[index]["updatedAt"] = Self.stamp(.now)
                    return state.measurements[index]
                }
                var edit = state.measurementEdits[id] ?? [:]
                edit.merge(body) { _, new in new }
                state.measurementEdits[id] = edit
                return edit.merging(["id": id, "userId": FixtureSwitches.seededUserID]) { old, _ in old }
            }
            return Self.answer(row)
        case ("DELETE", 3):
            let id = parts[2]
            withState { state in
                state.measurements.removeAll { $0["id"] as? String == id }
                state.deletedMeasurements.insert(id)
            }
            return Self.ok()
        default:
            return nil
        }
    }

    func patchMeasurementList(_ json: Any, query: [URLQueryItem]) -> Any {
        guard var list = json as? Object, let rows = list["measurements"] as? [Object] else { return json }
        let type = query.first { $0.name == "type" }?.value
        let limit = query.first { $0.name == "limit" }?.value.flatMap(Int.init)
        let (created, edits, deleted) = withState { ($0.measurements, $0.measurementEdits, $0.deletedMeasurements) }
        let kept = rows.compactMap { row -> Object? in
            guard let id = row["id"] as? String, !deleted.contains(id) else { return nil }
            return edits[id].map { row.merging($0) { _, new in new } } ?? row
        }
        let mine = created.filter { type == nil || $0["type"] as? String == type }
        guard !mine.isEmpty || kept.count != rows.count || !edits.isEmpty else { return json }
        let merged = (mine + kept).sorted {
            (Self.date($0["measuredAt"]) ?? .distantPast) > (Self.date($1["measuredAt"]) ?? .distantPast)
        }
        list["measurements"] = Array(merged.prefix(limit ?? merged.count))
        return list
    }

    func patchSeries(_ json: Any) -> Any {
        guard var series = json as? Object, let kind = series["kind"] as? String,
              let points = series["points"] as? [Object] else { return json }
        let (created, deleted) = withState { ($0.measurements, $0.deletedMeasurements) }
        let unitInHours = series["unit"] as? String == "h"
        var added: [Object] = []
        for row in created where Self.seriesKinds[row["type"] as? String ?? ""] == kind {
            guard let at = row["measuredAt"] as? String, var value = row["value"] as? Double else { continue }
            if unitInHours, row["unit"] as? String != "h" { value /= 60 }
            let diastolic = created.first {
                $0["type"] as? String == "BLOOD_PRESSURE_DIA" && $0["measuredAt"] as? String == at
            }?["value"] ?? NSNull()
            added.append(["id": row["id"] ?? "", "at": at, "value": value, "secondary": diastolic])
        }
        // A fixture point carries its row's index: `sweep-pt-<kind>-<n>`
        // belongs to the row `sweep-<kind>-<n>`.
        let kept = points.filter { point in
            guard let id = point["id"] as? String else { return true }
            return !deleted.contains(id.replacingOccurrences(of: "sweep-pt-", with: "sweep-"))
        }
        guard !added.isEmpty || kept.count != points.count else { return json }
        let all = (kept + added).sorted {
            (Self.date($0["at"]) ?? .distantPast) < (Self.date($1["at"]) ?? .distantPast)
        }
        series["points"] = all
        let values = all.compactMap { $0["value"] as? Double }
        if !values.isEmpty {
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)
            series["stats"] = [
                "mean": mean, "min": values.min() ?? 0, "max": values.max() ?? 0,
                "stdDev": spread.squareRoot(), "count": values.count
            ]
        }
        return series
    }

    // MARK: - Mood

    func moodWrite(method: String, parts: [String], body: Object) -> DemoMode.Answer? {
        guard parts.count >= 2, parts[0] == "api", parts[1] == "mood-entries" else { return nil }
        switch (method, parts.count) {
        case ("POST", 2):
            var entry: Object = [
                "tags": [Any](), "tagKeys": [Any](), "source": "MANUAL", "ratedFactors": [Any](),
                "moodLoggedAt": Self.stamp(.now)
            ]
            entry.merge(body.filter { !($0.value is NSNull) }) { _, new in new }
            entry["id"] = nextID("mood")
            withState { $0.moods.insert(entry, at: 0) }
            return Self.answer(entry, status: 201)
        case ("PUT", 3), ("PATCH", 3):
            let id = parts[2]
            let entry = withState { state -> Object in
                if let index = state.moods.firstIndex(where: { $0["id"] as? String == id }) {
                    state.moods[index].merge(body) { _, new in new }
                    state.moods[index]["id"] = id
                    return state.moods[index]
                }
                var edit = state.moodEdits[id] ?? [:]
                edit.merge(body) { _, new in new }
                edit["id"] = id
                state.moodEdits[id] = edit
                return edit
            }
            return Self.answer(entry)
        case ("DELETE", 3):
            let id = parts[2]
            withState { state in
                state.moods.removeAll { $0["id"] as? String == id }
                state.deletedMoods.insert(id)
            }
            return Self.ok()
        default:
            return nil
        }
    }

    func patchMoodList(_ json: Any) -> Any {
        let (created, edits, deleted) = withState { ($0.moods, $0.moodEdits, $0.deletedMoods) }
        guard !created.isEmpty || !edits.isEmpty || !deleted.isEmpty else { return json }
        var list = (json as? Object) ?? [:]
        let rows = (list["entries"] as? [Object]) ?? []
        let kept = rows.compactMap { row -> Object? in
            guard let id = row["id"] as? String, !deleted.contains(id) else { return nil }
            return edits[id].map { row.merging($0) { _, new in new } } ?? row
        }
        let all = (created + kept).sorted {
            (Self.date($0["moodLoggedAt"]) ?? .distantPast) > (Self.date($1["moodLoggedAt"]) ?? .distantPast)
        }
        list["entries"] = all
        var meta = (list["meta"] as? Object) ?? [:]
        meta["total"] = all.count
        list["meta"] = meta
        return list
    }
}
