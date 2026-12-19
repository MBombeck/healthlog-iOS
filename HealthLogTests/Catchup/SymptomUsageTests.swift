import Foundation
@testable import HealthLog
import Testing

/// #191 QoL — the symptoms offered by use, and a picked symptom starting on
/// its last intensity, as the web's quick entry does. #45 — several picked
/// at once, each with its own intensity.
@Suite("Symptoms by use with the last intensity (#191 QoL)")
struct SymptomUsageTests {
    private static func definition(_ id: String, count: Int?, last: String? = nil) -> SymptomDefinition {
        SymptomDefinition(
            id: id,
            label: id,
            recent: count.map { SymptomRecentUse(count30d: $0, lastOccurredAt: last) }
        )
    }

    private static func event(_ id: String, _ definitionId: String, intensity: Int) -> SymptomEvent {
        SymptomEvent(
            id: id,
            definitionId: definitionId,
            occurredAt: "2026-11-20T08:00:00Z",
            intensity: intensity,
            note: nil,
            episodeId: nil
        )
    }

    @Test("most used in 30 days first, the more recent ahead on a tie, unused in server order")
    func orderByUse() {
        let list = [
            Self.definition("unusedA", count: 0),
            Self.definition("twiceOld", count: 2, last: "2026-11-01T08:00:00Z"),
            Self.definition("noSummary", count: nil),
            Self.definition("five", count: 5, last: "2026-10-30T08:00:00Z"),
            Self.definition("twiceNew", count: 2, last: "2026-11-19T08:00:00Z"),
            Self.definition("unusedB", count: 0, last: "2026-08-01T08:00:00Z")
        ]
        let ordered = SymptomUsage.orderedByUse(list).map(\.id)
        #expect(ordered == ["five", "twiceNew", "twiceOld", "unusedA", "noSummary", "unusedB"])
    }

    @Test("without any summary the server's order stays")
    func olderServerKeepsOrder() {
        let list = ["c", "a", "b"].map { Self.definition($0, count: nil) }
        #expect(SymptomUsage.orderedByUse(list).map(\.id) == ["c", "a", "b"])
    }

    @Test("the last intensity is the newest occurrence's")
    func latestIntensity() {
        let events = [
            Self.event("e3", "cough", intensity: 6),
            Self.event("e2", "cough", intensity: 2),
            Self.event("e1", "headache", intensity: 4)
        ]
        #expect(SymptomUsage.latestIntensities(events) == ["cough": 6, "headache": 4])
    }

    @Test("a pick starts on the last intensity, a chosen intensity stays")
    func pickPresets() {
        var picks = SymptomPicks()
        // First pick with nothing set: its last intensity, marked as preset.
        picks.toggle("cough", last: 6)
        #expect(picks.intensities["cough"] == 6)
        #expect(picks.holdsPreset)
        // A second pick starts on its own last intensity, the first keeps its.
        picks.toggle("headache", last: 4)
        #expect(picks.picked == ["cough", "headache"])
        #expect(picks.intensities == ["cough": 6, "headache": 4])
        // A pick without history stays unset, so the entry is not complete.
        picks.toggle("nausea", last: nil)
        #expect(picks.intensities["nausea"] == nil)
        #expect(!picks.isComplete)
        // An intensity the person chose is theirs, no longer the preset.
        picks.setIntensity("cough", 3)
        picks.setIntensity("headache", 5)
        picks.setIntensity("nausea", 2)
        #expect(!picks.holdsPreset)
        #expect(picks.isComplete)
        // Removing a pick keeps its value; picking it again brings it back.
        picks.toggle("cough", last: 6)
        #expect(picks.picked == ["headache", "nausea"])
        picks.toggle("cough", last: 6)
        #expect(picks.intensities["cough"] == 3)
        #expect(picks.picked == ["headache", "nausea", "cough"])
    }

    @Test("the intensity set before the first pick goes to that pick, as on the web")
    func draftMovesToFirstPick() {
        var picks = SymptomPicks()
        #expect(!picks.isComplete)
        picks.draft = 7
        picks.toggle("cough", last: 2)
        #expect(picks.intensities["cough"] == 7)
        #expect(!picks.holdsPreset)
        // Later picks do not take the draft.
        picks.toggle("headache", last: nil)
        #expect(picks.intensities["headache"] == nil)
    }

    @Test("after a save that stopped part way only the unsaved picks stay")
    func keepOnlyUnsaved() {
        var picks = SymptomPicks(picked: ["a", "b", "c"], intensities: ["a": 1, "b": 2, "c": 3])
        picks.keepOnly(["c", "b"])
        #expect(picks.picked == ["b", "c"])
        #expect(picks.isComplete)
    }

    @Test("the definition reads `recent` and tolerates an odd or missing one")
    func decodesRecent() throws {
        let json = Data("""
        {"definitions":[
          {"id":"a","label":"Husten","sortOrder":0,"isActive":true,
           "recent":{"count30d":3,"maxIntensity30d":7,"lastOccurredAt":"2026-11-19T08:00:00.000Z"}},
          {"id":"b","label":"Kopfweh","sortOrder":1,"isActive":true,"recent":"odd"},
          {"id":"c","label":"Übelkeit","sortOrder":2,"isActive":true}
        ],"limit":30}
        """.utf8)
        let list = try JSONDecoder().decode(SymptomDefinitionList.self, from: json)
        #expect(list.definitions.count == 3)
        #expect(list.definitions[0].recent?.count30d == 3)
        #expect(list.definitions[0].recent?.lastOccurredDate != nil)
        #expect(list.definitions[1].recent == nil)
        #expect(list.definitions[2].recent == nil)
    }
}
