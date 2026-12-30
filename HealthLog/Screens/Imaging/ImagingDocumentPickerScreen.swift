import SwiftUI

/// Pick the documents of an exam or a vaccination from the vault, pushed
/// inside its sheet. A tap marks or unmarks a document; nothing is written
/// until the sheet saves (the links ride `documentIds`). Documents of the
/// `preferred` kind come first, then the rest, newest first; the search asks
/// the server.
struct ImagingDocumentPickerScreen: View {
    @Environment(\.appContainer) private var container

    let preferred: DocumentKind
    let onToggle: (ImagingLinkedFile, Bool) -> Void

    @State private var selected: Set<String>
    @State private var query = ""
    @State private var documents: [InboundDocument] = []
    @State private var isLoading = true
    @State private var failed = false
    @State private var searchDebounce: Task<Void, Never>?

    init(selected: [String], preferred: DocumentKind = .imaging, onToggle: @escaping (ImagingLinkedFile, Bool) -> Void) {
        _selected = State(initialValue: Set(selected))
        self.preferred = preferred
        self.onToggle = onToggle
    }

    var body: some View {
        List {
            if isLoading {
                HLAsyncListSkeletonRows()
            } else if failed {
                HLAsyncListErrorRow(retry: { await reload() })
            } else {
                Section {
                    if documents.isEmpty {
                        HLEmptyState(icon: "doc.text.magnifyingglass", title: "imaging.form.noDocuments")
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    } else {
                        ForEach(Self.ordered(documents, preferred: preferred)) { document in
                            row(document)
                        }
                    }
                }
                .hlFormRowSurface()
            }
        }
        .hlPageMargins()
        .navigationTitle(Text("imaging.form.pick"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("documents.linkPicker.searchPlaceholder"))
        .onChange(of: query) { _, _ in debounce() }
        .task { await reload() }
        .accessibilityIdentifier("imaging.picker")
    }

    private func row(_ document: InboundDocument) -> some View {
        let isOn = selected.contains(document.id)
        return HLRowButton {
            toggle(document, isOn: !isOn)
        } label: {
            HLRow(
                title: Text(verbatim: document.resolvedTitle ?? String(localized: "documents.card.untitled")),
                detail: Text(verbatim: DocumentFormat.mediumDate(document.displayDate)),
                accessory: isOn ? .symbol("checkmark") : .none
            ) {
                HLRowGlyph(symbol: DocumentKindMeta.icon(document.kind))
            }
        }
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityIdentifier("imaging.picker.row")
    }

    private func toggle(_ document: InboundDocument, isOn: Bool) {
        if isOn { selected.insert(document.id) } else { selected.remove(document.id) }
        let file = ImagingLinkedFile(
            id: document.id,
            label: document.resolvedTitle,
            date: document.documentDate
        )
        onToggle(file, isOn)
    }

    /// The preferred kind first; the server's order (newest first) within.
    nonisolated static func ordered(_ documents: [InboundDocument], preferred: DocumentKind = .imaging) -> [InboundDocument] {
        documents.filter { $0.kind == preferred } + documents.filter { $0.kind != preferred }
    }

    private func debounce() {
        searchDebounce?.cancel()
        searchDebounce = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    private func reload() async {
        guard let repo = container?.documentsRepo else { return }
        isLoading = documents.isEmpty
        defer { isLoading = false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            documents = try await repo.list(filter: DocumentListFilter(q: trimmed.isEmpty ? nil : trimmed), limit: 50).documents
            failed = false
        } catch {
            failed = true
        }
    }
}
