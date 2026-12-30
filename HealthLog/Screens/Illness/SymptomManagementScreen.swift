import SwiftUI

/// The person's symptoms: add, rename, order, hide and delete (#285).
/// Built like ``MoodTagManagementScreen``: a card of rows with a menu each,
/// a row to add one, and the hidden ones in a card of their own. A symptom
/// Apple Health brought in can be renamed and hidden, not deleted: it would
/// come back with the next sample.
struct SymptomManagementScreen: View {
    @Environment(\.appContainer) private var container

    @State private var store: SymptomDefinitionsStore?
    @State private var sheet: SymptomDefinitionSheet.Target?

    var body: some View {
        HLPage { content }
            .navigationTitle(Text("symptoms.manage.title"))
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("symptoms.manage")
            .task {
                guard store == nil, let container else { return }
                let gate = container.moduleGate
                let created = SymptomDefinitionsStore(repository: SymptomEventsRepository(api: container.api)) {
                    gate.offReason(.illness)
                }
                store = created
                await created.load()
            }
            .sheet(item: $sheet) { target in
                SymptomDefinitionSheet(target: target) { label, icon in
                    guard let store else { return nil }
                    if let definition = target.definition {
                        return await store.update(definition, label: label, icon: icon)
                    }
                    return await store.create(label: label, icon: icon)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch store?.state {
        case nil, .loading:
            HLCard("symptoms.manage.title") { HLBlockLoading(rows: 3) }
        case let .disabled(reason):
            FeatureDisabledCard(variant: .inline, reason: reason)
        case .failed:
            HLCard("symptoms.manage.title") {
                HLBlockFailure("symptoms.loadFailed") { await store?.load() }
            }
        case .loaded:
            if let store { loaded(store) }
        }
    }

    @ViewBuilder
    private func loaded(_ store: SymptomDefinitionsStore) -> some View {
        if let error = store.mutationError {
            HLCard {
                HLFormErrorText(error)
            }
        }
        HLCard("symptoms.manage.shown") {
            VStack(spacing: 0) {
                let shown = store.shown
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, definition in
                    row(definition) {
                        moveButtons(definition, index: index, count: shown.count, store: store)
                        Divider()
                        editButton(definition)
                        Button("Hide", systemImage: "eye.slash") {
                            change { await store.setShown(definition, false) }
                        }
                        deleteItem(definition, store: store)
                    }
                }
                HLSettingsActionRow(title: "symptoms.manage.new", presents: .create) {
                    open(.create)
                }
                .accessibilityIdentifier("symptoms.manage.add")
            }
        }
        .disabled(store.isMutating)
        if !store.hidden.isEmpty {
            HLCard("Hidden") {
                VStack(spacing: 0) {
                    ForEach(store.hidden) { definition in
                        row(definition) {
                            Button("Show", systemImage: "eye") {
                                change { await store.setShown(definition, true) }
                            }
                            editButton(definition)
                            deleteItem(definition, store: store)
                        }
                    }
                }
            }
            .disabled(store.isMutating)
        }
    }

    private func row(_ definition: SymptomDefinition, @ViewBuilder menu: @escaping () -> some View) -> some View {
        let name = SymptomEventFormat.label(definition.label)
        return HStack(spacing: HLSpace.md) {
            HLRowGlyph(symbol: SymptomIcon.systemImage(definition.icon))
            HLRowTitle(Text(verbatim: name))
            Spacer(minLength: HLSpace.sm)
            HLIconButton(systemImage: "ellipsis", label: LocalizedStringKey(name), menu: menu)
        }
        .padding(.vertical, HLSpace.sm)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("symptoms.manage.row.\(definition.id)")
    }

    @ViewBuilder
    private func moveButtons(
        _ definition: SymptomDefinition,
        index: Int,
        count: Int,
        store: SymptomDefinitionsStore
    ) -> some View {
        Button("Move up", systemImage: "arrow.up") {
            change { await store.move(definition, by: -1) }
        }
        .disabled(index == 0)
        Button("Move down", systemImage: "arrow.down") {
            change { await store.move(definition, by: 1) }
        }
        .disabled(index == count - 1)
    }

    private func editButton(_ definition: SymptomDefinition) -> some View {
        Button("Edit", systemImage: "pencil") { open(.edit(definition)) }
    }

    /// Everything logged under the symptom goes with it: asked first.
    @ViewBuilder
    private func deleteItem(_ definition: SymptomDefinition, store: SymptomDefinitionsStore) -> some View {
        if !definition.isBuiltIn {
            HLDeleteMenuItem(.confirmed(title: "symptoms.manage.delete.title", message: "symptoms.manage.delete.body") {
                guard !DemoNotice.intercept() else { return }
                await store.delete(definition)
            })
        }
    }

    private func open(_ target: SymptomDefinitionSheet.Target) {
        // Needs a real server: in the demo, a short notice.
        guard !DemoNotice.intercept() else { return }
        sheet = target
    }

    private func change(_ work: @escaping @MainActor () async -> Void) {
        guard !DemoNotice.intercept() else { return }
        Task { await work() }
    }
}
