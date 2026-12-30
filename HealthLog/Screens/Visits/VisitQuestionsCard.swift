import SwiftUI

/// The questions for a booked visit (#311): a plain list to tick off in
/// the consulting room, with a line to add one at its end. Every question is
/// the person's own; the app suggests none.
///
/// The card stands only while ``VisitQuestionsContract`` is open and the visit
/// was read with its questions.
struct VisitQuestionsCard: View {
    let store: VisitsStore
    let visit: Visit
    let canEdit: Bool

    @FocusState private var isTyping: Bool

    /// A visit ahead takes questions; afterwards the list stays readable, but
    /// an empty one says nothing. A visit read without its questions (`nil`)
    /// shows no card, or an empty list would pass for the whole of it. A
    /// question that was never saved keeps the card on a closed visit.
    nonisolated static func isShown(for visit: Visit, canEdit: Bool, hasUnsaved: Bool = false, isOpen: Bool) -> Bool {
        guard isOpen, let questions = visit.questions else { return false }
        return !questions.isEmpty || hasUnsaved || isWritable(visit, canEdit: canEdit)
    }

    /// Ticking, adding and deleting, all under one rule.
    nonisolated static func isWritable(_ visit: Visit, canEdit: Bool) -> Bool {
        canEdit && VisitQuestionsContract.isWritable(status: visit.status)
    }

    private var questions: [VisitQuestion] {
        visit.questions ?? []
    }

    private var draft: Binding<String> {
        Binding(get: { store.questionDraft(for: visit.id) }, set: { store.setQuestionDraft($0, for: visit.id) })
    }

    private var isWritable: Bool {
        Self.isWritable(visit, canEdit: canEdit)
    }

    var body: some View {
        HLSectionHeader("visits.questions.title", rank: .area)
        HLCard(layout: .rows) {
            ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
                row(question)
            }
            ForEach(store.refusedQuestions(for: visit.id)) { question in
                refusedRow(question)
            }
            // What was typed stays readable in its field, also when the visit
            // was closed meanwhile.
            if !draft.wrappedValue.isEmpty || (isWritable && questions.count < VisitQuestionsContract.limit) {
                addRow
            }
        }
        .accessibilityIdentifier("visits.detail.questions")
        .task(id: visit.id) { await store.followQuestions(for: visit.id) }
    }

    /// A question still on its way has no id yet and waits for its answer.
    @ViewBuilder
    private func row(_ question: VisitQuestion) -> some View {
        let choice = HLChoiceRow(title: Text(verbatim: question.text), isSelected: question.done, mode: .multiple) {
            if let id = question.id { send(.tick(id: id, done: !question.done)) }
        }
        .accessibilityIdentifier("visits.questions.row")
        if isWritable, let id = question.id {
            choice.contextMenu {
                HLDeleteMenuItem(.undoable { await store.editQuestions(.remove(id: id), for: visit.id) })
            }
        } else {
            choice.disabled(true)
        }
    }

    /// A question the server did not take. A tap opens its choices, which
    /// would be hard to find behind a long press.
    @ViewBuilder
    private func refusedRow(_ question: UnsentVisitQuestion) -> some View {
        if case let .add(text, _, _) = question.edit {
            Menu {
                if isWritable {
                    Button("settings.hkdiag.held_resend", systemImage: "arrow.clockwise") {
                        Task { await store.sendAgain(question, for: visit.id) }
                    }
                    Divider()
                }
                HLDeleteMenuItem(.undoable { await store.discard(question, for: visit.id) })
            } label: {
                HLRow(title: Text(verbatim: text), detail: Text("med.action_not_saved.title"))
            }
            .accessibilityIdentifier("visits.questions.refused")
        }
    }

    private var addRow: some View {
        TextField(text: draft, prompt: Text("visits.questions.add")) { Text("visits.questions.add") }
            .hlText(.rowTitle)
            .focused($isTyping)
            .submitLabel(.done)
            .onSubmit(add)
            .frame(minHeight: HLLayout.rowMinHeight)
            .accessibilityIdentifier("visits.questions.add")
    }

    /// Keeps the field open for the next question. One that could be kept
    /// nowhere comes back into it, before what was typed since.
    private func add() {
        guard let question = VisitQuestionsContract.trimmed(draft.wrappedValue) else { return }
        draft.wrappedValue = ""
        isTyping = true
        Task {
            guard await !store.editQuestions(.add(text: question), for: visit.id) else { return }
            let since = draft.wrappedValue
            draft.wrappedValue = since.isEmpty ? question : "\(question) \(since)"
        }
    }

    private func send(_ edit: VisitQuestionEdit) {
        Task { await store.editQuestions(edit, for: visit.id) }
    }
}
