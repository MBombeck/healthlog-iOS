import SwiftUI

/// **Visits** (HealthLog#2043; web `/care`): the booked visits ahead, soonest
/// first, then the past ones, newest first. A row is who the visit is with
/// over the date, time and specialty; a visit that was called off or missed
/// says so first in that line. A tap opens the visit with its reason and outcome in
/// full; on a wide window the visit stands beside the list, as on the imaging
/// page.
///
/// Read-only: visits are added and edited on the web. Reached from More beside
/// imaging and, on a regular window, from the sidebar's "Befunde"; both stand
/// only while ``VisitsAvailability`` says so. The list is read when the page
/// opens, never at launch.
struct VisitsScreen: View {
    @Environment(\.appContainer) private var container

    @State private var selection = HLPaneSelection<String>()

    private var store: VisitsStore? {
        container?.visitsStore
    }

    private var visitIDs: [String] {
        store?.all.map(\.id) ?? []
    }

    var body: some View {
        HLListDetail(detailAvailable: phase == .loaded && !visitIDs.isEmpty) { layout in
            listRoot(layout)
        } detail: {
            detailPane
        }
        .hlSectionRootTitle(Text("visits.title"), headsItself: !phase.isError)
        .accessibilityIdentifier("visits.screen")
        .task { await store?.load() }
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

    /// Nothing recorded yet, or a server without visits: a calm note, never
    /// an error. Visits are added on the web.
    private var emptyRows: some View {
        Section {
            Group {
                if store?.isRouteMissing == true {
                    HLEmptyState(icon: VisitsPresentation.symbol, title: "visits.title", message: "visits.unavailable")
                } else {
                    HLEmptyState(icon: VisitsPresentation.symbol, title: "visits.empty", message: "visits.empty.message")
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
        if !store.upcoming.isEmpty {
            Section {
                ForEach(store.upcoming) { visit in
                    row(visit, layout: layout, isSelected: visit.id == selectedID)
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
                    row(visit, layout: layout, isSelected: visit.id == selectedID)
                }
            } header: {
                HLSectionHeader("visits.past", rank: .group)
            }
            .hlFormRowSurface()
            .accessibilityIdentifier("visits.past")
        }
        Section {} footer: {
            HLSyncStatusFooter(screenLoading: store.isLoading)
        }
    }

    @ViewBuilder
    private func row(_ visit: Visit, layout: HLListDetailLayout.Resolution, isSelected: Bool) -> some View {
        let content = VisitRow(visit: visit)
        if layout.isSideBySide {
            HLRowButton { selection.select(visit.id) } label: { content }
                .listRowBackground(isSelected ? HLSurface.tertiary : HLSurface.secondary)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("visits.list.row")
        } else {
            content
                .hlRowLink(inList: true, value: VisitRoute(id: visit.id))
                .accessibilityIdentifier("visits.list.row")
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
