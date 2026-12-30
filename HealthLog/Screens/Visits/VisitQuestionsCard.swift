import SwiftUI

/// The questions for a booked visit (#311): a plain list to tick off in
/// the consulting room, with a line to add one at its end. Every question is
/// the person's own; the app suggests none.
///
/// Prepared ahead of the server: the card stands only while
/// ``VisitQuestionsContract`` is open.
struct VisitQuestionsCard: View {
    let store: VisitsStore
    let visit: Visit
    let canEdit: Bool

    @State private var text = ""
    @State private var isSaving = false
    @FocusState private var isTyping: Bool

    /// A visit ahead takes questions; afterwards the list stays readable, but
    /// an empty one says nothing.
    nonisolated static func isShown(for visit: Visit, canEdit: Bool, isOpen: Bool = VisitQuestionsContract.isOpen()) -> Bool {
        guard isOpen else { return false }
        return visit.questions?.isEmpty == false || (canEdit && visit.status == "PLANNED")
    }

    private var questions: [VisitQuestion] {
        visit.questions ?? []
    }

    var body: some View {
        HLSectionHeader("visits.questions.title", rank: .area)
        HLCard(layout: .rows) {
            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                row(question, at: index)
            }
            if canEdit, visit.status == "PLANNED", questions.count < VisitQuestionsContract.limit {
                addRow
            }
        }
        .accessibilityIdentifier("visits.detail.questions")
    }

    @ViewBuilder
    private func row(_ question: VisitQuestion, at index: Int) -> some View {
        let choice = HLChoiceRow(title: Text(verbatim: question.text), isSelected: question.done, mode: .multiple) {
            save(VisitQuestionList.toggling(index, in: questions))
        }
        .accessibilityIdentifier("visits.questions.row")
        if canEdit {
            choice.contextMenu {
                HLDeleteMenuItem(.undoable { save(VisitQuestionList.removing(index, from: questions)) })
            }
        } else {
            choice.disabled(true)
        }
    }

    private var addRow: some View {
        TextField(text: $text, prompt: Text("visits.questions.add")) { Text("visits.questions.add") }
            .hlText(.rowTitle)
            .focused($isTyping)
            .submitLabel(.done)
            .onSubmit(add)
            .frame(minHeight: HLLayout.rowMinHeight)
            .accessibilityIdentifier("visits.questions.add")
    }

    /// Keeps the field open for the next question; a refused one comes back
    /// into it.
    private func add() {
        let typed = text
        let changed = VisitQuestionList.adding(typed, to: questions)
        guard changed != questions else { return }
        text = ""
        isTyping = true
        Task {
            if await !store.saveQuestions(changed, for: visit), text.isEmpty { text = typed }
        }
    }

    private func save(_ changed: [VisitQuestion]) {
        guard changed != questions else { return }
        Task { await store.saveQuestions(changed, for: visit) }
    }
}
