import Foundation
@testable import HealthLog
import Testing

/// An action inside a form that closes it ("Pause", "Used up") threw away
/// what was typed: the host closed the sheet past the unsaved-changes question.
@Suite("Actions that close a form ask about unsaved input")
@MainActor
struct ClosingActionTests {
    @Test("without unsaved input it runs at once and asks nothing")
    func clean() {
        var closing = HLClosingAction()
        var ran = 0
        closing.run(isDirty: false) { ran += 1 }
        #expect(ran == 1)
        #expect(!closing.isAsking)
    }

    @Test("with unsaved input it waits for the answer and runs once")
    func dirty() {
        var closing = HLClosingAction()
        var ran = 0
        closing.run(isDirty: true) { ran += 1 }
        #expect(ran == 0)
        #expect(closing.isAsking)
        closing.isAsking = false // the dialog closes itself before the answer runs
        closing.proceed()
        closing.proceed()
        #expect(ran == 1)
    }

    @Test("keeping the input runs nothing, and the next action is the one asked for")
    func kept() {
        var closing = HLClosingAction()
        var ran: [String] = []
        closing.run(isDirty: true) { ran.append("pause") }
        closing.isAsking = false
        closing.run(isDirty: true) { ran.append("used up") }
        closing.proceed()
        #expect(ran == ["used up"])
    }

    /// The two sheets whose own actions make the host close them. A new
    /// lifecycle action that calls the host past ``HLClosingAction`` shows here.
    @Test("the medication and supply sheets hand every closing action through it", arguments: [
        ("EditMedicationSheet+Lifecycle.swift", "runLifecycle {", 2),
        ("MedicationSupplyEditorSheet.swift", "report(onUpdate(patch))", 1)
    ])
    func sheetsUseIt(_ file: String, _ call: String, _ calls: Int) throws {
        let screens = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Screens/Medications/\(file)")
        let source = try String(contentsOf: screens, encoding: .utf8)
        #expect(source.contains("closing.run(isDirty: isDirty)"))
        #expect(source.contains(".hlClosingAction($closing)"))
        // "End" asks its own question, which names the lost input.
        #expect(source.components(separatedBy: call).count - 1 == calls)
    }
}
