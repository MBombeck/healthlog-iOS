import SwiftUI

/// "Belongs to visit": the visits a filed record may come from, as one row
/// (`GET /api/encounters/suggest`, #279). Which visits are offered is the
/// server's rule. The row stands only while there is one to offer, and it
/// never holds up a save.
struct VisitSuggestionPicker: View {
    let candidates: [VisitSuggestions.Candidate]
    @Binding var selection: String?

    var body: some View {
        HLFormPicker("visits.suggestion.title", selection: $selection, options: [nil] + candidates.map { Optional($0.id) }) { id in
            candidates.first { $0.id == id }.map { Text(verbatim: VisitsPresentation.choice($0)) } ?? Text("visits.suggestion.none")
        }
        .accessibilityIdentifier("visits.suggestion")
    }
}

/// The same offer on a document's page: a choice files the document at once,
/// and then the visit stands among the related records.
struct DocumentVisitSuggestionCard: View {
    let documentID: String
    let candidates: [VisitSuggestions.Candidate]
    let onLinked: @MainActor () async -> Void

    @Environment(\.appContainer) private var container
    @State private var selection: String?
    @State private var error: String?

    var body: some View {
        HLCard(layout: .rows) {
            VisitSuggestionPicker(candidates: candidates, selection: $selection)
            if let error {
                HLFormErrorText(error)
            }
        }
        .onChange(of: selection) { _, chosen in
            if let chosen { Task { await link(chosen) } }
        }
    }

    private func link(_ id: String) async {
        guard let store = container?.visitsStore else { return }
        error = nil
        if await store.linkDocument(documentID, to: id) {
            await onLinked()
        } else {
            error = store.lastError
            store.clearError()
            selection = nil
        }
    }
}

extension View {
    /// Asks for the visits near `day` and keeps them in `suggestions`; `nil`
    /// asks for nothing.
    func visitSuggestions(
        day: Date?,
        into suggestions: Binding<VisitSuggestions>,
        selection: Binding<String?> = .constant(nil)
    ) -> some View {
        modifier(VisitSuggestionsReader(day: day, suggestions: suggestions, selection: selection))
    }
}

private struct VisitSuggestionsReader: ViewModifier {
    let day: Date?
    @Binding var suggestions: VisitSuggestions
    @Binding var selection: String?

    @Environment(\.appContainer) private var container

    func body(content: Content) -> some View {
        content.task(id: day.map { Calendar.current.startOfDay(for: $0) }) { await ask() }
    }

    private func ask() async {
        guard let day, let store = container?.visitsStore else { return }
        let answer = await store.suggestions(anchor: day)
        guard !Task.isCancelled else { return }
        suggestions = answer
        // Another day has other visits: a choice still offered is kept, else
        // the one the server is sure of stands chosen, of several none.
        if !answer.candidates.contains(where: { $0.id == selection }) { selection = answer.preselected }
    }
}
