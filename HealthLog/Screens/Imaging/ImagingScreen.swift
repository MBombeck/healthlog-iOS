import SwiftUI

/// **Imaging** (server 1.50.0, `records.imaging`, #203; web `/imaging`):
/// one group of rows per year, newest exam first. A row is the exam (type, body part
/// and side) over one meta line (day and clinic); the trailing value is how
/// many files are filed against it. A tap opens the exam; on a wide window
/// the exam stands beside the list, as on the lab results page.
///
/// Reached from More beside the lab results and, on a regular window, from
/// the sidebar's "Befunde"; both stand only while ``ImagingModule`` says so.
/// Adding needs WRITE on the labs section, editing and deleting MANAGE.
struct ImagingScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?

    @State private var showAdd = false
    @State private var editing: ImagingExam?
    @State private var selection = HLPaneSelection<String>()
    @State private var showsDetailBeside = false

    private var store: ImagingStore? {
        container?.imagingStore
    }

    private var permissions: ImagingPermissions {
        guard let authStore, case let .authenticated(user) = authStore.phase else { return .owner }
        return ImagingPermissions(active: user.accountAccess.active)
    }

    private var examIDs: [String] {
        store?.exams.map(\.id) ?? []
    }

    var body: some View {
        HLListDetail(detailAvailable: phase == .loaded && !examIDs.isEmpty) { layout in
            listRoot(layout)
                .onChange(of: layout.isSideBySide, initial: true) { _, beside in showsDetailBeside = beside }
        } detail: {
            detailPane
        }
        .hlSectionRootTitle(Text("imaging.title"), headsItself: !phase.isError)
        .hlPageActions(pageActions)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("imaging.screen")
        .task { await store?.load() }
        .sheet(isPresented: $showAdd) {
            if let store { ImagingExamSheet(store: store, exam: nil, permissions: permissions) }
        }
        .sheet(item: $editing) { exam in
            if let store { ImagingExamSheet(store: store, exam: exam, permissions: permissions) }
        }
        .navigationDestination(for: ImagingExamRoute.self) { route in
            if let store { ImagingExamDetailScreen(store: store, examID: route.id, permissions: permissions) }
        }
    }

    private func listRoot(_ layout: HLListDetailLayout.Resolution) -> some View {
        HLAsyncListScreen(
            phase: phase,
            refresh: store.map { store in { await store.load() } },
            loading: {
                SectionRootHeader("imaging.title", inList: true)
                HLAsyncListSkeletonRows()
            },
            empty: {
                SectionRootHeader("imaging.title", inList: true)
                emptyRows
            },
            content: {
                SectionRootHeader("imaging.title", inList: true)
                if let store { examRows(store: store, layout: layout) }
            }
        )
        .hlPageMargins()
        .hlScrollEdgeSoft()
    }

    private var phase: HLAsyncListPhase {
        guard let store else { return .loading }
        if store.exams.isEmpty {
            if store.isLoading || !store.hasLoaded && store.lastError == nil { return .loading }
            if store.lastError != nil, !store.hasLoaded { return .error(retry: { await store.load() }) }
            return .empty
        }
        return .loaded
    }

    /// The empty page is the group's one way in, as on the web.
    private var emptyRows: some View {
        Section {
            HLEmptyState(icon: ImagingSymbols.module, title: "imaging.title") {
                if permissions.canAdd {
                    HLButton("imaging.addFirst", systemImage: "plus", variant: .secondary) { showAdd = true }
                        .accessibilityIdentifier("imaging.empty.add")
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        .hlFormRowSurface()
        .accessibilityIdentifier("imaging.empty")
    }

    @ViewBuilder
    private func examRows(store: ImagingStore, layout: HLListDetailLayout.Resolution) -> some View {
        let selectedID = layout.isSideBySide ? selection.resolvedOrFirst(in: examIDs) : nil
        // One group per year: a long history (40 exams) reads in steps.
        ForEach(ImagingPresentation.yearGroups(store.exams)) { group in
            Section {
                ForEach(group.exams) { exam in
                    row(exam, store: store, layout: layout, isSelected: exam.id == selectedID)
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
        _ exam: ImagingExam,
        store: ImagingStore,
        layout: HLListDetailLayout.Resolution,
        isSelected: Bool
    ) -> some View {
        let content = ImagingExamRow(exam: exam)
        if layout.isSideBySide {
            HLRowButton { selection.select(exam.id) } label: { content }
                .listRowBackground(isSelected ? HLSurface.tertiary : HLSurface.secondary)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .modifier(ImagingRowSwipe(exam: exam, store: store, canManage: permissions.canManage) { editing = exam })
        } else {
            content
                .hlRowLink(inList: true, value: ImagingExamRoute(id: exam.id))
                .modifier(ImagingRowSwipe(exam: exam, store: store, canManage: permissions.canManage) { editing = exam })
        }
    }

    /// The selected exam beside the list.
    @ViewBuilder
    private var detailPane: some View {
        if let store, let id = selection.resolvedOrFirst(in: examIDs) {
            ImagingExamDetailScreen(store: store, examID: id, permissions: permissions, isEmbedded: true)
                .id(id)
        } else {
            Color.clear.background(HLSurface.primary)
        }
    }

    /// Adding is the plus; the exam beside the list brings its edit and
    /// delete into the same bar.
    private var pageActions: HLTabHeaderActions {
        var actions: [HLTabHeaderAction] = []
        if showsDetailBeside, let store, let id = selection.resolvedOrFirst(in: examIDs) {
            actions += ImagingExamDetailScreen.actions(
                exam: store.exam(id: id),
                permissions: permissions,
                store: store,
                edit: { editing = store.exam(id: id) },
                deleted: { selection.select(nil) }
            ).items
        }
        if permissions.canAdd, phase == .loaded {
            actions.append(.add(label: "imaging.createTitle", identifier: "imaging.toolbar.add") { showAdd = true })
        }
        return HLTabHeaderActions(actions)
    }
}

/// One exam on a navigation path.
struct ImagingExamRoute: Hashable {
    let id: String
}

/// One exam in the list: type with body part and side over the day and the
/// clinic; the number of files as the value.
struct ImagingExamRow: View {
    let exam: ImagingExam

    var body: some View {
        let count = ImagingPresentation.visibleDocuments(exam).count
        HLRow(
            title: Text(verbatim: exam.title),
            detail: ImagingPresentation.detail(exam).map { Text(verbatim: $0) },
            value: count > 0 ? Text(count, format: .number) : nil
        ) {
            HLRowGlyph(symbol: ImagingSymbols.module)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(verbatim: ImagingPresentation.fileCount(exam) ?? ""))
        .accessibilityIdentifier("imaging.list.row")
    }
}

/// Edit and delete on a swipe, for a reader with MANAGE only.
private struct ImagingRowSwipe: ViewModifier {
    let exam: ImagingExam
    let store: ImagingStore
    let canManage: Bool
    let edit: () -> Void

    func body(content: Content) -> some View {
        if canManage {
            content
                .hlSwipeDelete(.confirmed(title: "imaging.deleteTitle", message: "imaging.deleteDescription") {
                    await store.delete(exam)
                }) {
                    Button("imaging.editTitle", systemImage: "pencil", action: edit)
                        .tint(HLAccent.userBrandTint)
                }
        } else {
            content
        }
    }
}
