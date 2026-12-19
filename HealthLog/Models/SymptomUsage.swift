import Foundation

/// The order the symptoms are offered in, and the intensity a picked one
/// starts on, as the web's quick entry has them (`orderSymptomsByUse`,
/// `latestIntensityById` in `symptom-chip-filter.ts`).
///
/// The symptoms felt most in the last 30 days come first, the more recently
/// felt one ahead on a tie; every symptom not used in that time follows in
/// the server's own order. A picked symptom starts on the intensity it was
/// last logged with, so a recurring complaint is one tap and a glance.
enum SymptomUsage {
    /// The definitions in the order of use. Pure; the server's order is kept
    /// among the unused ones and on a full tie.
    static func orderedByUse(_ definitions: [SymptomDefinition]) -> [SymptomDefinition] {
        let indexed = Array(definitions.enumerated())
        let used = indexed
            .filter { ($0.element.recent?.count30d ?? 0) > 0 }
            .sorted { lhs, rhs in
                let lc = lhs.element.recent?.count30d ?? 0
                let rc = rhs.element.recent?.count30d ?? 0
                if lc != rc { return lc > rc }
                let lt = lhs.element.recent?.lastOccurredDate ?? .distantPast
                let rt = rhs.element.recent?.lastOccurredDate ?? .distantPast
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        let unused = definitions.filter { ($0.recent?.count30d ?? 0) == 0 }
        return used + unused
    }

    /// Each symptom's most recent intensity, from occurrences listed newest
    /// first (the order `GET /api/symptoms/events` answers in).
    static func latestIntensities(_ events: [SymptomEvent]) -> [String: Int] {
        var latest: [String: Int] = [:]
        for event in events where latest[event.definitionId] == nil && !event.definitionId.isEmpty {
            latest[event.definitionId] = event.intensity
        }
        return latest
    }
}

/// The symptoms picked in one entry, as the web's quick entry holds them
/// (`useSymptomPicks`): several that came together are logged at once, each
/// with its own intensity, the time, note and episode shared.
///
/// The picks keep the order they were tapped in. Before the first pick one
/// intensity row stands alone (`draft`); the first pick takes its value. A
/// later pick starts on the symptom's last intensity (``presets`` names those
/// still holding it). Removing a pick keeps its value, so tapping it again
/// brings it back as it was.
struct SymptomPicks: Equatable, Sendable {
    var picked: [String] = []
    var intensities: [String: Int] = [:]
    var presets: Set<String> = []
    var draft: Int?

    /// Picks `id`, or removes it when it is picked. `last` is the symptom's
    /// last logged intensity.
    mutating func toggle(_ id: String, last: Int?) {
        if picked.contains(id) {
            picked.removeAll { $0 == id }
            return
        }
        if picked.isEmpty, let draft {
            intensities[id] = draft
            presets.remove(id)
        } else if let last, intensities[id] == nil {
            intensities[id] = last
            presets.insert(id)
        }
        picked.append(id)
    }

    /// A value the person set is theirs, no longer the preset.
    mutating func setIntensity(_ id: String, _ value: Int?) {
        presets.remove(id)
        intensities[id] = value
    }

    /// Every pick has an intensity, and there is at least one.
    var isComplete: Bool {
        !picked.isEmpty && picked.allSatisfy { intensities[$0] != nil }
    }

    /// A pick still on its last intensity, so the page says so.
    var holdsPreset: Bool {
        picked.contains { presets.contains($0) }
    }

    /// After a save that stopped part way, only the picks that did not land
    /// stay, so saving again writes the rest once.
    mutating func keepOnly(_ ids: [String]) {
        picked = picked.filter { ids.contains($0) }
    }
}
