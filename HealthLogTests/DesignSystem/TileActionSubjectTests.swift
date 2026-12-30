import Foundation
@testable import HealthLog
import Testing

/// **A button on a card says what it acts on.**
///
/// Six medication cards read "Take, button" six times in VoiceOver's list of
/// buttons, and "Tap Take" meant nothing to Voice Control. The parameter has no
/// default, so a new card has to decide.
@Suite("Tile actions name their object")
struct TileActionSubjectTests {
    @Test("two cards, two labels; the short title still works by voice")
    func labels() {
        let lisinopril = HLTileAction.spokenLabel(title: "Take", subject: "Lisinopril 5 mg")
        #expect(lisinopril == "Take, Lisinopril 5 mg")
        #expect(lisinopril != HLTileAction.spokenLabel(title: "Take", subject: "Bisoprolol 2.5 mg"))
        #expect(HLTileAction.inputLabels(title: "Take", subject: "Lisinopril 5 mg") == ["Take Lisinopril 5 mg", "Take"])
    }

    @Test("no object: the title alone", arguments: [nil, ""])
    func withoutSubject(subject: String?) {
        #expect(HLTileAction.spokenLabel(title: "Take", subject: subject) == "Take")
        #expect(HLTileAction.inputLabels(title: "Take", subject: subject) == ["Take"])
    }

    @Test("only a page with a single object leaves it out")
    func whoLeavesItOut() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog")
        let allowed: Set = ["MedicationDetailDoseActions.swift", "HLBuildingBlockGallery+Actions.swift"]
        var seen: Set<String> = []
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        for case let file as URL in files where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("HLTileActions("), source.contains("subject: nil") else { continue }
            seen.insert(file.lastPathComponent)
        }
        #expect(seen == allowed)
    }

    /// The card reads the age of a state the server has not confirmed. The
    /// overdue mark is missing then, and nothing else says why.
    @Test("the medication card's label carries the age of its state")
    func ageOfTheState() {
        let label = MedicationCategoryStatusRow.accessibilityCategoryStatusLabel
        #expect(label("Vitamin", nil, "As of 18:12") == "Vitamin. As of 18:12")
        #expect(label(nil, .late, nil) == MedicationDosePhase.overdue.title)
        #expect(label(nil, nil, nil).isEmpty)
    }
}
