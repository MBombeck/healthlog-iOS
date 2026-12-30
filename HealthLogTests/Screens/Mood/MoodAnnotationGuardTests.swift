import Foundation
@testable import HealthLog
import Testing

/// The mood sheet saves the face at once and the annotation only on "Done".
/// The cross and the swipe threw a typed note, tags and ratings away without
/// a word, and a refused write closed the sheet over them.
@Suite("Mood check-in asks before an annotation is lost")
struct MoodAnnotationGuardTests {
    private func entry(note: String? = nil, tagKeys: [String] = []) -> MoodEntry {
        MoodEntry(
            id: "e1", mood: ServerMoodLevel(score: 4), tags: [], tagKeys: tagKeys,
            moodLoggedAt: Date(timeIntervalSince1970: 1_790_000_000), source: nil, note: note
        )
    }

    private func holds(
        _ entry: MoodEntry?, note: String = "", tags: [String] = [], tagKeys: Set<String> = [], ratings: [String: Int] = [:],
        moved: Bool = false
    ) -> Bool {
        MoodScreen.holdsAnnotation(for: entry, note: note, tags: tags, tagKeys: tagKeys, ratings: ratings, moved: moved)
    }

    @Test("Before a face and with the face alone the sheet leaves at once")
    func faceOnly() {
        #expect(!holds(nil, note: "typed"))
        #expect(!holds(entry()))
        #expect(!holds(entry(), note: "  \n"))
        #expect(!holds(entry(note: "Walk", tagKeys: ["sun"]), note: "Walk", tagKeys: ["sun"]))
    }

    @Test("A note, a tag of either kind or a rating asks first")
    func input() {
        #expect(holds(entry(), note: "Walk in the park"))
        #expect(holds(entry(), tags: ["park"]))
        #expect(holds(entry(), tagKeys: ["sun"]))
        #expect(holds(entry(), ratings: ["energy": 3]))
        #expect(holds(entry(), moved: true), "a date picked after the face is input too")
        #expect(holds(entry(note: "Walk"), note: ""), "a deleted note is a change too")
        #expect(HLSheetBar.closeStep(isDirty: holds(entry(), note: "Walk"), isBusy: false) == .asksFirst)
    }

    @Test("Only a stored or queued annotation closes the sheet")
    func refusedWriteStays() {
        #expect(MoodScreen.isKept(saved: true, error: nil))
        #expect(MoodScreen.isKept(saved: false, error: .network(.timeout)))
        #expect(!MoodScreen.isKept(saved: false, error: .server(status: 422, code: nil, message: "")))
        #expect(!MoodScreen.isKept(saved: false, error: nil))
    }
}
