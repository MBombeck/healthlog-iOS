import SwiftUI

/// **Vaccinations** (HealthLog#2057; web `/vaccinations`): one group of rows
/// per year, newest dose first. A row is the vaccine over the day and its
/// place in the series. A tap opens the dose; on a wide window the dose
/// stands beside the list, as on the imaging page.
///
/// Reached from More beside the illness journal and the seizure diary and, on
/// a regular window, from the sidebar's "Befunde"; both stand only while
/// ``VaccinationsAvailability`` says so. Logging needs WRITE on the profile
/// section, editing and deleting MANAGE. The list is read when the page
/// opens, never at launch.
struct VaccinationsScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?

    @State private var showAdd = false
    @State private var editing: Vaccination?
    @State private var selection = HLPaneSelection<String>()
    @State private var showsDetailBeside = false

    private var store: VaccinationsStore? {
        container?.vaccinationsStore
    }

    private var permissions: VaccinationPermissions {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return .owner }
        return VaccinationPermissions(active: user.accountAccess.active)
    }

    private var doseIDs: [String] {
        store?.vaccinations.map(\.id) ?? []
    }

    var body: some View {
        HLListDetail(detailAvailable: phase == .loaded && !doseIDs.isEmpty) { layout in
            listRoot(layout)
                .onChange(of: layout.isSideBySide, initial: true) { _, beside in showsDetailBeside = beside }
        } detail: {
            detailPane
        }
        .hlSectionRootTitle(Text("vaccinations.title"), headsItself: !phase.isError)
        .hlPageActions(pageActions)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("vaccinations.screen")
        .task { await store?.load() }
        .sheet(isPresented: $showAdd) {
            if let store { VaccinationSheet(store: store, dose: nil) }
        }
        .sheet(item: $editing) { dose in
            if let store { VaccinationSheet(store: store, dose: dose) }
        }
        .navigationDestination(for: VaccinationRoute.self) { route in
            if let store { VaccinationDetailScreen(store: store, doseID: route.id, permissions: permissions) }
        }
    }

    private func listRoot(_ layout: HLListDetailLayout.Resolution) -> some View {
        HLAsyncListScreen(
            phase: phase,
            refresh: store.map { store in { await store.load(forceRevalidate: true) } },
            loading: {
                SectionRootHeader("vaccinations.title", inList: true)
                HLAsyncListSkeletonRows()
            },
            empty: {
                SectionRootHeader("vaccinations.title", inList: true)
                emptyRows
            },
            content: {
                SectionRootHeader("vaccinations.title", inList: true)
                if let store { doseRows(store: store, layout: layout) }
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

    /// Nothing recorded yet: the calm note of the web and the one way in.
    private var emptyRows: some View {
        Section {
            HLEmptyState(
                icon: VaccinationsPresentation.symbol,
                title: "vaccinations.empty.title",
                message: "vaccinations.empty.description"
            ) {
                if permissions.canAdd {
                    HLButton("vaccinations.createTitle", systemImage: "plus", variant: .secondary) { showAdd = true }
                        .accessibilityIdentifier("vaccinations.empty.add")
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .hlFormRowSurface()
        .accessibilityIdentifier("vaccinations.empty")
    }

    @ViewBuilder
    private func doseRows(store: VaccinationsStore, layout: HLListDetailLayout.Resolution) -> some View {
        let selectedID = layout.isSideBySide ? selection.resolvedOrFirst(in: doseIDs) : nil
        if let error = store.lastError {
            Section { HLFormErrorText(error) }
                .hlFormRowSurface()
        }
        ForEach(VaccinationsPresentation.yearGroups(store.vaccinations)) { group in
            Section {
                ForEach(group.doses) { dose in
                    row(dose, store: store, layout: layout, isSelected: dose.id == selectedID)
                }
            } header: {
                HLSectionHeader(verbatim: group.title, rank: .group)
            }
            .hlFormRowSurface()
        }
        Section {} footer: {
            HLSyncStatusFooter(screenLoading: store.isLoading)
        }
    }

    @ViewBuilder
    private func row(
        _ dose: Vaccination,
        store: VaccinationsStore,
        layout: HLListDetailLayout.Resolution,
        isSelected: Bool
    ) -> some View {
        let content = VaccinationRow(dose: dose)
        let swipe = VaccinationRowSwipe(dose: dose, store: store, canManage: permissions.canManage) { editing = dose }
        if layout.isSideBySide {
            HLRowButton { selection.select(dose.id) } label: { content }
                .listRowBackground(isSelected ? HLSurface.tertiary : HLSurface.secondary)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("vaccinations.list.row")
                .modifier(swipe)
        } else {
            content
                .hlRowLink(inList: true, value: VaccinationRoute(id: dose.id))
                .accessibilityIdentifier("vaccinations.list.row")
                .modifier(swipe)
        }
    }

    /// The selected dose beside the list.
    @ViewBuilder
    private var detailPane: some View {
        if let store, let id = selection.resolvedOrFirst(in: doseIDs) {
            VaccinationDetailScreen(store: store, doseID: id, permissions: permissions, isEmbedded: true)
                .id(id)
        } else {
            Color.clear.background(HLSurface.primary)
        }
    }

    /// Logging is the plus; the dose beside the list brings its edit and
    /// delete into the same bar.
    private var pageActions: HLTabHeaderActions {
        var actions: [HLTabHeaderAction] = []
        if showsDetailBeside, let store, let id = selection.resolvedOrFirst(in: doseIDs) {
            actions += VaccinationDetailScreen.actions(
                dose: store.vaccination(id: id),
                permissions: permissions,
                store: store,
                edit: { editing = store.vaccination(id: id) },
                deleted: { selection.select(nil) }
            ).items
        }
        if permissions.canAdd, phase == .loaded {
            actions.append(.add(label: "vaccinations.createTitle", identifier: "vaccinations.toolbar.add") { showAdd = true })
        }
        return HLTabHeaderActions(actions)
    }
}

/// One dose on a navigation path.
struct VaccinationRoute: Hashable {
    let id: String
}

/// One dose in the list: the vaccine over the day and its place in the series.
struct VaccinationRow: View {
    let dose: Vaccination

    var body: some View {
        HLRow(
            title: Text(verbatim: VaccinationsPresentation.title(dose)),
            detail: VaccinationsPresentation.detail(dose).map { Text(verbatim: $0) }
        ) {
            HLRowGlyph(symbol: VaccinationsPresentation.symbol)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Edit and delete on a swipe, for a reader with MANAGE only. Delete asks
/// first.
private struct VaccinationRowSwipe: ViewModifier {
    let dose: Vaccination
    let store: VaccinationsStore
    let canManage: Bool
    let edit: () -> Void

    func body(content: Content) -> some View {
        if canManage {
            content
                .hlSwipeDelete(.confirmed(title: "vaccinations.deleteTitle", message: "vaccinations.deleteDescription") {
                    await store.delete(dose)
                }) {
                    Button("vaccinations.editTitle", systemImage: "pencil", action: edit)
                        .tint(HLAccent.userBrandTint)
                }
        } else {
            content
        }
    }
}
