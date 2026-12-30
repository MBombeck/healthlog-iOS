import SwiftUI

/// The record's address book (#279): doctors and practices, by name. The
/// same list keeps the entries (from the visit page) and chooses one (from a
/// visit, a vaccination or a treatment series), so adding and correcting an
/// entry is never further away than the choice itself.
///
/// Adding needs WRITE on the profile section, changing and removing MANAGE. A
/// removed entry leaves its name on the visits that carried it.
struct PractitionersScreen: View {
    /// The entry chosen in a form; `nil` keeps the list.
    private let selection: Binding<String?>?
    /// The entry the edited record already names.
    private let original: String?
    /// A form with a second person to clear.
    private let onDeleted: (String) -> Void

    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthStore.self) private var authStore: AuthStore?
    @State private var editing: PractitionerEditTarget?
    @State private var query = ""
    @State private var error: String?

    init(selection: Binding<String?>? = nil, original: String? = nil, onDeleted: @escaping (String) -> Void = { _ in }) {
        self.selection = selection
        self.original = original
        self.onDeleted = onDeleted
    }

    private var store: PractitionersStore? {
        container?.practitionersStore
    }

    private var permissions: VisitPermissions {
        .current(authStore)
    }

    var body: some View {
        let entries = store?.entries ?? []
        List {
            if store?.hasFailed == true {
                HLAsyncListErrorRow(retry: { await store?.load() })
            } else if store?.hasLoaded != true {
                HLAsyncListSkeletonRows()
            } else if entries.isEmpty {
                emptySection
            } else {
                Section {
                    if selection != nil {
                        HLChoiceRow("vaccinations.form.siteNone", isSelected: selection?.wrappedValue == nil) { choose(nil) }
                            .accessibilityIdentifier("practitioners.none")
                    }
                    let shown = PractitionerWording.matching(query, in: entries)
                    ForEach(shown) { entry in row(entry) }
                    if shown.isEmpty {
                        HLEmptyState(icon: PractitionerWording.symbol, title: "visits.link.noMatch")
                            .hlFreeAreaListRow()
                    }
                }
                .hlFormRowSurface()
            }
            if let error, !error.isEmpty {
                Section { HLFormErrorText(error) }
                    .hlFormRowSurface()
            }
        }
        .scrollContentBackground(.hidden)
        .background(HLSurface.primary)
        .hlPageMargins()
        .navigationTitle(Text("practitioners.title"))
        .navigationBarTitleDisplayMode(.inline)
        .modifier(VisitListSearch(isOn: entries.count > VisitListSearch.threshold, query: $query))
        .hlPageActions(actions)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("practitioners.list")
        .task { await store?.load() }
        .sheet(item: $editing) { target in
            if let store {
                PractitionerSheet(store: store, entry: target.entry) { saved in
                    // A new entry was added to be chosen.
                    if target.entry == nil, let selection { selection.wrappedValue = saved.id }
                    if target.entry != nil { namesChanged() }
                }
            }
        }
    }

    private var emptySection: some View {
        Section {
            HLEmptyState(icon: PractitionerWording.symbol, title: "practitioners.empty") {
                if permissions.canAdd {
                    HLButton("practitioners.createTitle", systemImage: "plus", variant: .secondary) { editing = .new }
                        .accessibilityIdentifier("practitioners.empty.add")
                }
            }
            .hlFreeAreaListRow()
        }
    }

    private var actions: HLTabHeaderActions {
        guard permissions.canAdd, store?.entries.isEmpty == false else { return .none }
        return [.add(label: "practitioners.createTitle", identifier: "practitioners.add") { editing = .new }]
    }

    @ViewBuilder
    private func row(_ entry: PractitionerEntry) -> some View {
        let title = Text(verbatim: PractitionerWording.title(entry))
        let detail = PractitionerWording.detail(entry).map { Text(verbatim: $0) }
        if let selection {
            HLChoiceRow(title: title, detail: detail, isSelected: selection.wrappedValue == entry.id) { choose(entry.id) }
                .accessibilityIdentifier("practitioners.option")
                .modifier(PractitionerRowActions(
                    isOn: permissions.canManage,
                    delete: { await delete(entry) },
                    edit: { editing = .edit(entry) }
                ))
        } else if permissions.canManage {
            HLRowButton { editing = .edit(entry) } label: {
                HLRow(title: title, detail: detail, accessory: .chevron) { HLRowGlyph(symbol: PractitionerWording.symbol) }
            }
            .accessibilityIdentifier("practitioners.row")
            .modifier(PractitionerRowActions(isOn: true, delete: { await delete(entry) }, edit: { editing = .edit(entry) }))
        } else {
            HLRow(title: title, detail: detail) { HLRowGlyph(symbol: PractitionerWording.symbol) }
        }
    }

    private func choose(_ id: String?) {
        selection?.wrappedValue = id
        dismiss()
    }

    private func delete(_ entry: PractitionerEntry) async {
        error = await store?.delete(entry)
        guard error == nil else { return }
        if let selection {
            selection.wrappedValue = PractitionerEntry.choice(selection.wrappedValue, afterDeleting: entry.id, original: original)
        }
        onDeleted(entry.id)
    }

    /// The visits show the name from the address book: read them again.
    private func namesChanged() {
        guard let visits = container?.visitsStore, visits.hasLoaded else { return }
        Task { await visits.load(forceRevalidate: true) }
    }
}

/// Edit and delete on a swipe and in the row's menu.
private struct PractitionerRowActions: ViewModifier {
    let isOn: Bool
    let delete: @MainActor () async -> Void
    let edit: () -> Void

    func body(content: Content) -> some View {
        if isOn {
            content.hlRowActions(
                delete: .confirmed(title: "practitioners.deleteTitle", message: "practitioners.deleteDescription") { await delete() },
                edit: HLRowEdit(perform: edit)
            )
        } else {
            content
        }
    }
}

/// Which entry the sheet edits.
enum PractitionerEditTarget: Identifiable {
    case new
    case edit(PractitionerEntry)

    var id: String {
        entry?.id ?? "new"
    }

    var entry: PractitionerEntry? {
        if case let .edit(entry) = self { return entry }
        return nil
    }
}

/// How an entry reads in a list and in a form.
enum PractitionerWording {
    static let symbol = "stethoscope"

    static func title(_ entry: PractitionerEntry) -> String {
        VisitsPresentation.trimmed(entry.name) ?? VisitsPresentation.trimmed(entry.practice) ?? ""
    }

    /// The specialty and the practice, the practice only beside a name.
    static func detail(_ entry: PractitionerEntry) -> String? {
        let practice = VisitsPresentation.trimmed(entry.practice)
        return HLRowDetail.joined([VisitsPresentation.trimmed(entry.specialty), practice == title(entry) ? nil : practice])
    }

    /// The entries that hold every word of `query`, as the server's search
    /// looks through name, practice and specialty.
    static func matching(_ query: String, in entries: [PractitionerEntry]) -> [PractitionerEntry] {
        let words = query.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return entries }
        return entries.filter { entry in
            let text = [entry.name, entry.practice, entry.specialty].compactMap(\.self).joined(separator: " ")
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }
}

/// The doctor or practice in a form: the chosen name and the way to the
/// address book. One row for visits, vaccinations and treatment series.
struct PractitionerPickerRow: View {
    let title: LocalizedStringKey
    @Binding var selection: String?
    /// The entry the record already names, shown before the address book is
    /// read and when it is no longer in it.
    var current: SeriesPractitioner?
    /// For a form that names a second person: an entry was deleted here.
    var onDeleted: (String) -> Void = { _ in }

    @Environment(\.appContainer) private var container

    var body: some View {
        HLSettingsActionRow(title: title, presents: .push) {
            if let name {
                HLSettingsRowValueText(value: name)
            } else {
                HLSettingsRowValueText(value: String(localized: "vaccinations.form.siteNone"))
            }
        } destination: {
            PractitionersScreen(selection: $selection, original: current?.id, onDeleted: onDeleted)
        }
        .task {
            if container?.practitionersStore.hasLoaded == false { await container?.practitionersStore.load() }
        }
        .accessibilityIdentifier("practitioners.field")
    }

    private var name: String? {
        guard let selection else { return nil }
        if let entry = container?.practitionersStore.entry(id: selection) { return PractitionerWording.title(entry) }
        return current?.id == selection ? current?.displayName : nil
    }
}
