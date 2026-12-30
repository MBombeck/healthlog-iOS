import SwiftUI

/// What is filed against a visit, in its form: one row per kind of record
/// with how many are filed, each opening its picker. Nothing is written until
/// the sheet saves.
struct VisitLinksSection: View {
    @Binding var draft: VisitDraft
    let families: [VisitLinkFamily]

    var body: some View {
        Section {
            ForEach(families) { family in
                row(family)
            }
        } header: {
            HLSectionHeader("related.title")
        }
    }

    private func row(_ family: VisitLinkFamily) -> some View {
        let ids = draft[keyPath: family.path]
        return HLSettingsActionRow(title: family.title, presents: .push) {
            if !ids.isEmpty {
                HLSettingsRowValueText(value: ids.count.formatted())
            }
        } destination: {
            if family == .documents {
                ImagingDocumentPickerScreen(selected: ids, preferred: .doctorReport) { file, isOn in
                    toggle(file.id, isOn: isOn, in: family)
                }
            } else {
                VisitLinkPickerScreen(family: family, selected: ids) { toggle($0, isOn: $1, in: family) }
            }
        }
        .accessibilityIdentifier("visits.form.links.\(family.rawValue)")
    }

    private func toggle(_ id: String, isOn: Bool, in family: VisitLinkFamily) {
        draft[keyPath: family.path] = VisitLinkFamily.toggling(id, isOn: isOn, in: draft[keyPath: family.path])
    }
}

extension VisitLinkFamily {
    var title: LocalizedStringKey {
        switch self {
        case .documents: "documents.list.title"
        case .labResults: "labs.list.title"
        case .medications: "Medications"
        case .conditions: "Conditions"
        }
    }

    var symbol: String {
        switch self {
        case .documents: RelatedLink.Kind.document.icon
        case .labResults: RelatedLink.Kind.labResult.icon
        case .medications: RelatedLink.Kind.medication.icon
        case .conditions: RelatedLink.Kind.conditionEpisode.icon
        }
    }
}

/// Pick lab results, medications or conditions for a visit, pushed inside its
/// sheet: the circles of a multiple choice, as everywhere conditions are
/// linked. Documents have a picker of their own with the vault's search.
struct VisitLinkPickerScreen: View {
    let family: VisitLinkFamily
    let onToggle: (String, Bool) -> Void

    @Environment(\.appContainer) private var container
    @State private var selected: Set<String>
    @State private var options: [VisitLinkOption] = []
    @State private var isLoading = true
    @State private var failed = false
    @State private var query = ""

    init(family: VisitLinkFamily, selected: [String], onToggle: @escaping (String, Bool) -> Void) {
        self.family = family
        self.onToggle = onToggle
        _selected = State(initialValue: Set(selected))
    }

    var body: some View {
        List {
            if isLoading {
                HLAsyncListSkeletonRows()
            } else if failed {
                HLAsyncListErrorRow(retry: { await load() })
            } else {
                Section {
                    let shown = VisitLinkOption.matching(query, in: options)
                    if shown.isEmpty {
                        HLEmptyState(icon: family.symbol, title: options.isEmpty ? "visits.link.empty" : "visits.link.noMatch")
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(shown) { option in
                            HLChoiceRow(
                                title: Text(verbatim: option.title),
                                detail: option.detail.map { Text(verbatim: $0) },
                                isSelected: selected.contains(option.id),
                                mode: .multiple
                            ) { toggle(option.id) }
                                .accessibilityIdentifier("visits.link.option")
                        }
                    }
                }
                .hlFormRowSurface()
            }
        }
        .hlPageMargins()
        .navigationTitle(Text(family.title))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(VisitListSearch(isOn: options.count > VisitListSearch.threshold, query: $query))
        .task { await load() }
        .accessibilityIdentifier("visits.link.picker")
    }

    private func toggle(_ id: String) {
        let isOn = !selected.contains(id)
        if isOn { selected.insert(id) } else { selected.remove(id) }
        onToggle(id, isOn)
    }

    private func load() async {
        guard let container else { return }
        isLoading = options.isEmpty
        defer { isLoading = false }
        do {
            options = try await VisitLinkOption.load(family, from: container)
            failed = false
        } catch {
            failed = true
        }
    }
}

/// A search field over a list the app already holds, once it is long enough
/// to look for something.
struct VisitListSearch: ViewModifier {
    static let threshold = 12

    let isOn: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if isOn {
            content.searchable(text: $query, prompt: Text("documents.filter.searchPrompt"))
        } else {
            content
        }
    }
}

/// One record a visit can be linked to.
struct VisitLinkOption: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String?

    /// The options whose title or detail holds every word of `query`.
    static func matching(_ query: String, in options: [VisitLinkOption]) -> [VisitLinkOption] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return options }
        return options.filter { option in
            let text = [option.title, option.detail ?? ""].joined(separator: " ")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// The record's own list of that family. Lab results newest first, as the
    /// lab list pages them.
    @MainActor
    static func load(_ family: VisitLinkFamily, from container: AppContainer) async throws -> [VisitLinkOption] {
        switch family {
        case .documents:
            []
        case .labResults:
            try await container.labsRepo.labs().results.map { row in
                VisitLinkOption(
                    id: row.id,
                    title: row.analyte,
                    detail: RelatedRecordFormat.date(row.takenAt, kind: .labResult)
                )
            }
        case .medications:
            try await container.medicationsRepo.list().map { medication in
                VisitLinkOption(id: medication.id, title: medication.name, detail: VisitsPresentation.trimmed(medication.shownDose))
            }
        case .conditions:
            try await container.illnessRepo.episodes().map { episode in
                VisitLinkOption(id: episode.id, title: episode.label, detail: nil)
            }
        }
    }
}
