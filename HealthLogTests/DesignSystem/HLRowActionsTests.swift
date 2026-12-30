@testable import HealthLog
import SwiftUI
import Testing

/// The row's edit entry, the same on the swipe and in the context menu.
@MainActor
@Suite("Row actions")
struct HLRowActionsTests {
    @Test("Without words of its own the edit entry says the control word")
    func editDefaultsToControlWord() {
        #expect(HLRowEdit {}.title == HLControlWord.edit.key)
        #expect(HLRowEdit("vaccinations.editTitle") {}.title == "vaccinations.editTitle")
        #expect(HLRowEdit.symbol == "pencil")
    }

    @Test("The edit entry runs what the row hands it")
    func editRunsTheAction() {
        var opened = 0
        let edit = HLRowEdit { opened += 1 }
        edit.perform()
        #expect(opened == 1)
    }
}
