import SwiftUI

/// Add or change one entry of the address book: a name or a practice is
/// enough, everything else may stay empty. On server 1.51 the practices and
/// specialties already in the address book stand under their field while a new
/// entry is typed; a known practice brings its address and phone along.
struct PractitionerSheet: View {
    let store: PractitionersStore
    let entry: PractitionerEntry?
    let onSaved: (PractitionerEntry) -> Void

    @State private var draft: PractitionerDraft
    @State private var suggestions = PractitionerSuggestions.none
    /// The entry as the server has it; `nil` until a new one is saved.
    @State private var saved: PractitionerEntry?
    @State private var attempt = CreateAttempt<PractitionerWrite>()
    @State private var saveError: String?
    @FocusState private var nameFocused: Bool

    init(store: PractitionersStore, entry: PractitionerEntry?, onSaved: @escaping (PractitionerEntry) -> Void = { _ in }) {
        self.store = store
        self.entry = entry
        self.onSaved = onSaved
        _saved = State(initialValue: entry)
        _draft = State(initialValue: PractitionerDraft(entry: entry))
    }

    var body: some View {
        HLSheetScaffold(
            entry == nil ? "practitioners.createTitle" : "practitioners.editTitle",
            action: entry == nil
                ? .add(isEnabled: draft.canSave) { await save() }
                : .save(isEnabled: draft.canSave) { await save() },
            isDirty: draft != PractitionerDraft(entry: entry)
        ) {
            Form {
                Group {
                    whoSection
                    contactSection
                    if let saveError, !saveError.isEmpty {
                        Section { HLFormErrorText(saveError) }
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
            .accessibilityIdentifier("practitioners.sheet")
            .task {
                guard entry == nil else { return }
                try? await Task.sleep(for: HLSheet.focusDelay)
                nameFocused = true
            }
            .task { if entry == nil { suggestions = await store.suggestions() } }
        }
    }

    private var whoSection: some View {
        Section {
            field("Name", \.name, limit: PractitionerDraft.Limit.name, identifier: "practitioners.field.name")
                .focused($nameFocused)
                .textContentType(.name)
            field(
                "visits.field.specialty",
                \.specialty,
                limit: PractitionerDraft.Limit.specialty,
                identifier: "practitioners.field.specialty"
            )
            PractitionerSuggestionChips(known: suggestions.specialties, typed: draft.specialty) { draft.specialty = $0 }
            HLFormField("visits.field.practice") {
                TextField(
                    text: Binding(
                        get: { draft.practice },
                        set: {
                            draft.setPractice(
                                VaccinationDraft.capped($0, at: PractitionerDraft.Limit.practice),
                                known: suggestions.practices
                            )
                        }
                    ),
                    prompt: Text(verbatim: "")
                ) { Text("visits.field.practice") }
                    .accessibilityIdentifier("practitioners.field.practice")
            }
            PractitionerSuggestionChips(known: suggestions.practices.map(\.practice), typed: draft.practice) {
                draft.setPractice($0, known: suggestions.practices)
            }
        } footer: {
            if !draft.canSave {
                Text("practitioners.form.hint")
            }
        }
    }

    private var contactSection: some View {
        Section {
            field("practitioners.field.phone", \.phone, limit: PractitionerDraft.Limit.phone, identifier: "practitioners.field.phone")
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)
            field(
                "Address", \.location, limit: PractitionerDraft.Limit.location,
                identifier: "practitioners.field.address", axis: .vertical
            )
            field("Note", \.note, limit: PractitionerDraft.Limit.note, identifier: "practitioners.field.note", axis: .vertical)
        }
    }

    private func field(
        _ title: LocalizedStringKey,
        _ path: WritableKeyPath<PractitionerDraft, String>,
        limit: Int,
        identifier: String,
        axis: Axis = .horizontal
    ) -> some View {
        HLFormField(title) {
            TextField(
                text: Binding(
                    get: { draft[keyPath: path] },
                    set: { draft[keyPath: path] = VaccinationDraft.capped($0, at: limit) }
                ),
                prompt: Text(verbatim: ""),
                axis: axis
            ) { Text(title) }
                .lineLimit(axis == .vertical ? 1 ... 6 : 1 ... 1)
                .accessibilityIdentifier(identifier)
        }
    }

    private func save() async -> Bool {
        saveError = nil
        guard draft.canSave else { return false }
        if saved == nil {
            guard let body = draft.createBody(), await keep(store.create(body, attempt: attempt)) else { return false }
            if attempt.filed == body { return finish() }
            // An earlier try had landed after all: what changed since follows.
        }
        guard let current = saved else { return false }
        let patch = draft.patch(from: PractitionerDraft(entry: current))
        guard !patch.isEmpty else { return finish() }
        guard await keep(store.update(id: current.id, patch)) else { return false }
        return finish()
    }

    private func finish() -> Bool {
        if let saved { onSaved(saved) }
        return true
    }

    /// Takes the entry over, or shows why it was not saved.
    private func keep(_ result: PractitionersStore.SaveResult) -> Bool {
        switch result {
        case let .saved(entry):
            saved = entry
            return true
        case let .refused(sentence):
            saveError = sentence
            return false
        }
    }
}

/// What the address book already holds, under the field it belongs to: only
/// while something is typed, and never the text already there.
private struct PractitionerSuggestionChips: View {
    static let limit = 4

    let known: [String]
    let typed: String
    let choose: (String) -> Void

    var body: some View {
        let shown = Self.shown(known, typed: typed)
        if !shown.isEmpty {
            HLFlowLayout {
                ForEach(shown, id: \.self) { word in
                    HLChip(verbatim: word, isSelected: false) { choose(word) }
                        .accessibilityIdentifier("practitioners.suggestion")
                }
            }
        }
    }

    static func shown(_ known: [String], typed: String) -> [String] {
        guard PractitionerDraft.cleaned(typed) != nil else { return [] }
        let hits = LabPanelSuggestions.matches(typed: typed, panels: known, limit: limit)
        return hits.contains { LabPanelSuggestions.same(typed, $0) } ? [] : hits
    }
}
