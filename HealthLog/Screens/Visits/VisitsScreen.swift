import SwiftUI

/// **Visits** (HealthLog#2043; web `/care`): the booked visits ahead, soonest
/// first, then the past ones, newest first. A row is who the visit is with
/// over the date, time and specialty; a visit that was called off or missed
/// says so first in that line. A tap opens the visit with its reason and outcome in
/// full; on a wide window the visit stands beside the list, as on the imaging
/// page.
///
/// Adding needs WRITE on the profile section, editing and deleting MANAGE
/// (#279). Under the visits stand the address book and, where there is
/// one, the history of procedures. Reached from More beside imaging and, on a
/// regular window, from the sidebar's "Befunde"; both stand only while
/// ``VisitsAvailability`` says so. The list is read when the page opens, never
/// at launch.
struct VisitsScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?

    @State private var sheet: VisitSheetTarget?
    @State private var selection = HLPaneSelection<String>()
    @State private var showsDetailBeside = false

    private var store: VisitsStore? {
        container?.visitsStore
    }

    private var permissions: VisitPermissions {
        .current(authStore)
    }

    private var visitIDs: [String] {
        store?.all.map(\.id) ?? []
    }

    var body: some View {
        HLListDetail(kind: .rows, detailAvailable: phase == .loaded && !visitIDs.isEmpty) { layout in
            listRoot(layout)
                .onChange(of: layout.isSideBySide, initial: true) { _, beside in showsDetailBeside = beside }
                .hlHoldsPane($selection, in: visitIDs, while: layout.showsDetail)
        } detail: {
            detailPane
        }
        .hlSectionRootTitle(Text("visits.title"), headsItself: !phase.isError)
        .hlPageActions(pageActions)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("visits.screen")
        .task { await store?.load() }
        .sheet(item: $sheet) { target in
            if let store { VisitSheet(store: store, target: target) }
        }
        .navigationDestination(for: VisitRoute.self) { route in
            if let store { VisitDetailScreen(store: store, visitID: route.id) }
        }
    }

    private func listRoot(_ layout: HLListDetailLayout.Resolution) -> some View {
        HLAsyncListScreen(
            phase: phase,
            refresh: store.map { store in { await store.load(forceRevalidate: true) } },
            loading: {
                SectionRootHeader("visits.title", inList: true)
                HLAsyncListSkeletonRows()
            },
            empty: {
                SectionRootHeader("visits.title", inList: true)
                emptyRows
            },
            content: {
                SectionRootHeader("visits.title", inList: true)
                if let store { visitRows(store: store, layout: layout) }
            }
        )
        .hlPageMargins()
        .hlScrollEdgeSoft()
    }

    private var phase: HLAsyncListPhase {
        guard let store else { return .loading }
        if store.isEmpty {
            if store.isLoading || !store.hasLoaded && store.lastError == nil { return .loading }
            if store.lastError != nil, !store.hasLoaded { return .error(retry: { await store.load() }) }
            return .empty
        }
        return .loaded
    }

    /// Nothing recorded yet, with the one way in, or a server without visits:
    /// a calm note, never an error.
    private var emptyRows: some View {
        Section {
            Group {
                if store?.isRouteMissing == true {
                    HLEmptyState(icon: VisitsPresentation.symbol, title: "visits.title", message: "visits.unavailable")
                } else {
                    HLEmptyState(icon: VisitsPresentation.symbol, title: "visits.empty") {
                        if permissions.canAdd {
                            HLButton("visit.form.createTitle", systemImage: "plus", variant: .secondary) { sheet = .new() }
                                .accessibilityIdentifier("visits.empty.add")
                        }
                    }
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .hlFormRowSurface()
        .accessibilityIdentifier("visits.empty")
    }

    @ViewBuilder
    private func visitRows(store: VisitsStore, layout: HLListDetailLayout.Resolution) -> some View {
        let selectedID = layout.isSideBySide ? selection.resolvedOrFirst(in: visitIDs) : nil
        if let error = store.lastError {
            Section { HLFormErrorText(error) }
                .hlFormRowSurface()
        }
        if !store.upcoming.isEmpty {
            Section {
                ForEach(store.upcoming) { visit in
                    row(visit, store: store, layout: layout, isSelected: visit.id == selectedID)
                }
            } header: {
                HLSectionHeader("visits.upcoming", rank: .group)
            }
            .hlFormRowSurface()
            .accessibilityIdentifier("visits.upcoming")
        }
        if !store.past.isEmpty {
            Section {
                ForEach(store.past) { visit in
                    row(visit, store: store, layout: layout, isSelected: visit.id == selectedID)
                }
            } header: {
                HLSectionHeader("visits.past", rank: .group)
            }
            .hlFormRowSurface()
            .accessibilityIdentifier("visits.past")
        }
        Section {
            HLSettingsActionRow(title: "practitioners.title", presents: .push) { PractitionersScreen() }
                .accessibilityIdentifier("visits.practitioners")
            if Self.showsProcedures(store.past) {
                HLSettingsActionRow(title: "visits.procedures.title", presents: .push) { ProceduresScreen(store: store) }
                    .accessibilityIdentifier("visits.openProcedures")
            }
        }
        .hlFormRowSurface()
        Section {} footer: {
            HLSyncStatusFooter(screenLoading: store.isLoading)
        }
    }

    /// The history stands once there is a procedure to show, or the list is
    /// full and an older one may lie beyond it.
    nonisolated static func showsProcedures(_ past: [Visit], knowsProcedures: Bool = VisitServerSupport.procedures()) -> Bool {
        knowsProcedures && (past.count >= VisitsRepository.armLimit || past.contains { $0.kind == "PROCEDURE" && $0.status == "DONE" })
    }

    @ViewBuilder
    private func row(
        _ visit: Visit,
        store: VisitsStore,
        layout: HLListDetailLayout.Resolution,
        isSelected: Bool
    ) -> some View {
        let content = VisitRow(visit: visit)
        let swipe = VisitRowSwipe(visit: visit, store: store, canManage: permissions.canManage) { sheet = .edit(visit.id) }
        if layout.isSideBySide {
            HLRowButton { selection.select(visit.id) } label: { content }
                .hlPaneRow(isSelected: isSelected)
                .accessibilityIdentifier("visits.list.row")
                .modifier(swipe)
        } else {
            content
                .hlRowLink(inList: true, value: VisitRoute(id: visit.id))
                .accessibilityIdentifier("visits.list.row")
                .modifier(swipe)
        }
    }

    /// The selected visit beside the list.
    @ViewBuilder
    private var detailPane: some View {
        if let store, let id = selection.resolvedOrFirst(in: visitIDs) {
            VisitDetailScreen(store: store, visitID: id, isEmbedded: true)
                .id(id)
        } else {
            Color.clear.background(HLSurface.primary)
        }
    }

    /// Adding is the plus; the visit beside the list brings its edit and
    /// delete into the same bar.
    private var pageActions: HLTabHeaderActions {
        var actions: [HLTabHeaderAction] = []
        if showsDetailBeside, let store, let id = selection.resolvedOrFirst(in: visitIDs) {
            actions += VisitDetailScreen.actions(
                visit: store.visit(id: id),
                permissions: permissions,
                store: store,
                edit: { sheet = .edit(id) },
                deleted: { selection.select(nil) }
            ).items
        }
        if permissions.canAdd, phase == .loaded {
            actions.append(.add(label: "visit.form.createTitle", identifier: "visits.toolbar.add") { sheet = .new() })
        }
        return HLTabHeaderActions(actions)
    }
}

/// One visit on a navigation path.
struct VisitRoute: Hashable {
    let id: String
}

/// One visit in the list: who over when; a called-off or missed visit says so first.
struct VisitRow: View {
    let visit: Visit

    var body: some View {
        HLRow(
            title: Text(verbatim: VisitsPresentation.title(visit)),
            detail: VisitsPresentation.detail(visit).map { Text(verbatim: $0) }
        ) {
            HLRowGlyph(symbol: VisitsPresentation.symbol)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Edit and delete on a swipe and in the row's menu, for a reader with MANAGE
/// only. A deleted visit can be brought back from the undo hint.
private struct VisitRowSwipe: ViewModifier {
    let visit: Visit
    let store: VisitsStore
    let canManage: Bool
    let edit: () -> Void

    func body(content: Content) -> some View {
        if canManage {
            content
                .hlRowActions(
                    delete: .undoable { await store.delete(visit) },
                    edit: HLRowEdit("visit.form.editTitle", perform: edit)
                )
        } else {
            content
        }
    }
}
