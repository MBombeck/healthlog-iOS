import SwiftUI

/// The search over the record as a page (#289), from the magnifier of
/// More: the system's search field with the keyboard up, and the hits under
/// it. A hit is pushed onto the same stack, so back leads to the hits as they
/// were. A wide window has the field in its sidebar instead
/// (`AuthenticatedShell+SplitView`).
struct RecordSearchScreen: View {
    @Environment(\.appContainer) private var container

    var body: some View {
        if let store = container?.recordSearchStore {
            RecordSearchPageBody(store: store)
        }
    }
}

private struct RecordSearchPageBody: View {
    @Bindable var store: RecordSearchStore
    @State private var isFieldPresented = false

    var body: some View {
        List {
            if store.phase == .idle {
                HLEmptyState(icon: HLTabHeaderAction.searchSymbol, title: "search.title", message: "search.scope")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                RecordSearchSections(store: store, opening: .push)
                    .hlFormRowSurface()
            }
        }
        .hlPageMargins()
        .hlScrollEdgeSoft()
        .navigationTitle(Text("search.title"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $store.query,
            isPresented: $isFieldPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("search.title")
        )
        // The way back stays in the bar while the field has the keyboard.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        // The words are health data; the keyboard has nothing to learn from them.
        .autocorrectionDisabled()
        .accessibilityIdentifier("search.screen")
        .onAppear {
            // The keyboard comes up for a new search, not on the way back
            // from a hit.
            if !store.isActive { isFieldPresented = true }
        }
    }
}
