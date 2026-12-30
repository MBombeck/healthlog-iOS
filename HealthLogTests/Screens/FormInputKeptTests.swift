import Foundation
@testable import HealthLog
import Testing

/// What a person has typed is not replaced by an answer that comes late, by
/// another day, or by a save that leaves it out.
@Suite("Forms keep what was typed")
@MainActor
struct FormInputKeptTests {
    private let today = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("another day over changes waits for the answer, without changes it is taken")
    func dayChange() {
        let load = DayLogPrefill()
        let yesterday = today.addingTimeInterval(-86400)
        #expect(load.pick(yesterday, isDirty: false) == yesterday)
        #expect(load.pendingDay == nil)
        #expect(load.pick(yesterday, isDirty: true) == nil)
        #expect(load.pendingDay == yesterday)
    }

    @Test("the fields of a day open with the day, and stay shut when it could not be read")
    func fieldsOpenWithTheDay() async {
        let load = DayLogPrefill()
        #expect(!load.canEdit)
        _ = await load.load(key: "2026-12-24") { () -> Int? in
            #expect(!load.canEdit, "nothing typed before the answer")
            return 1
        }
        #expect(load.canEdit)
        _ = await load.load(key: "2026-12-23") { () -> Int? in throw HLError.offline }
        #expect(!load.canEdit)
    }

    /// Every form that fills itself from ``DayLogPrefill`` locks its fields and
    /// guards its day row. A third one has to do the same.
    @Test("every day form uses both guards")
    func everyDayForm() throws {
        let screens = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "HealthLog/Screens")
        let files = try #require(FileManager.default.enumerator(at: screens, includingPropertiesForKeys: nil))
        var forms: [String] = []
        for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "DayLogPrefill.swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("DayLogPrefill()") else { continue }
            forms.append(file.lastPathComponent)
            #expect(source.contains(".dayLogChangeGuard("), "\(file.lastPathComponent)")
            #expect(source.contains(".pick($0, isDirty: isDirty)"), "\(file.lastPathComponent)")
            #expect(source.contains(".disabled(!dayLoad.canEdit)"), "\(file.lastPathComponent)")
        }
        #expect(forms.sorted() == ["CycleCaptureSheet.swift", "LogDaySheet.swift"])
    }

    @Test("a note typed while the stored one could not be read is sent, an empty field is not")
    func labNote() {
        #expect(EditLabResultSheet.noteToSend(" fasting ", isRead: false) == .set("fasting"))
        #expect(EditLabResultSheet.noteToSend("", isRead: false) == .unchanged)
        #expect(EditLabResultSheet.noteToSend("fasting", isRead: true) == .set("fasting"))
        #expect(EditLabResultSheet.noteToSend("", isRead: true) == .clear)
    }

    // MARK: - Mood sheet

    @Test("the first face records, another one corrects, the same one does nothing")
    func moodFaces() {
        #expect(MoodScreen.FaceTap.of(4, open: false, saved: nil) == .record)
        #expect(MoodScreen.FaceTap.of(4, open: true, saved: 1) == .correct)
        #expect(MoodScreen.FaceTap.of(4, open: true, saved: 4) == .keep)
        #expect(MoodScreen.FaceTap.of(4, open: true, saved: nil) == .correct, "a level this build cannot name")
    }
}
