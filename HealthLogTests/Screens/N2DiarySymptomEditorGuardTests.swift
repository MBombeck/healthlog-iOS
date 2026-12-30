import Foundation
@testable import HealthLog
import Testing

/// The symptom editor is a pushed page. Leaving it with input asks first,
/// leaving it untouched goes at once, and while it saves it does not go.
@Suite("Symptom editor asks before input is lost")
struct N2DiarySymptomEditorGuardTests {
    private let start = SymptomEventSheet.Draft(
        definitionId: nil,
        intensity: nil,
        occurredAt: Date(timeIntervalSince1970: 1_800_000_000),
        episodeId: "episode-1",
        note: ""
    )

    /// What a tap on back does with the page's draft: the rule of every form
    /// (``HLSheetBar/closeStep(isDirty:isBusy:)``), carried by `hlConfirmBar`.
    private func step(_ current: SymptomEventSheet.Draft, isWorking: Bool = false) -> HLSheetBar.CloseStep {
        HLSheetBar.closeStep(isDirty: start != current, isBusy: isWorking)
    }

    @Test func untouchedPageLeavesOnBack() {
        #expect(step(start) == .leaves)
    }

    @Test func chosenIntensityAsksOnBack() {
        var edited = start
        edited.intensity = 6
        #expect(step(edited) == .asksFirst)
    }

    @Test func typedNoteAsksOnBack() {
        var edited = start
        edited.note = "Kopfschmerz am Abend"
        #expect(step(edited) == .asksFirst)
    }

    @Test func movedTimeOrEpisodeAsksOnBack() {
        var moved = start
        moved.occurredAt = start.occurredAt.addingTimeInterval(-3600)
        #expect(step(moved) == .asksFirst)
        var unlinked = start
        unlinked.episodeId = nil
        #expect(step(unlinked) == .asksFirst)
    }

    @Test func savingPageStays() {
        var edited = start
        edited.intensity = 3
        #expect(step(edited, isWorking: true) == .locked)
        #expect(step(start, isWorking: true) == .locked)
    }

    @Test func revertedInputLeavesAgain() {
        var edited = start
        edited.intensity = 4
        edited.intensity = nil
        #expect(step(edited) == .leaves)
    }
}
