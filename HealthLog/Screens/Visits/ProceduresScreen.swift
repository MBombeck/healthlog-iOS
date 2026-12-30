import SwiftUI

/// The procedures and operations a person had (#279), newest first, one
/// group per year. A row is the body site with its side, or who the visit was
/// with where no site was noted; a tap opens the visit. Read-only: a procedure
/// is a visit of that kind and is added and edited as one.
struct ProceduresScreen: View {
    let store: VisitsStore

    @State private var hasFailed = false
    @State private var hasLoaded = false

    var body: some View {
        HLAsyncListScreen(
            phase: phase,
            refresh: { await load() },
            loading: { HLAsyncListSkeletonRows() },
            empty: {
                Section {
                    HLEmptyState(icon: VisitsPresentation.procedureSymbol, title: "visits.procedures.empty")
                        .hlFreeAreaListRow()
                }
            },
            content: {
                ForEach(VisitYearGroup.groups(store.procedures)) { group in
                    Section {
                        ForEach(group.visits) { visit in
                            HLRow(
                                title: Text(verbatim: VisitsPresentation.procedureTitle(visit)),
                                detail: VisitsPresentation.procedureDetail(visit).map { Text(verbatim: $0) }
                            ) {
                                HLRowGlyph(symbol: VisitsPresentation.procedureSymbol)
                            }
                            .accessibilityElement(children: .combine)
                            .hlRowLink(inList: true) { VisitDetailScreen(store: store, visitID: visit.id) }
                            .accessibilityIdentifier("visits.procedures.row")
                        }
                    } header: {
                        HLSectionHeader(verbatim: group.title, rank: .group)
                    }
                    .hlFormRowSurface()
                }
            }
        )
        .hlPageMargins()
        .navigationTitle(Text("visits.procedures.title"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("visits.procedures")
        .task { await load() }
    }

    private var phase: HLAsyncListPhase {
        if !store.procedures.isEmpty { return .loaded }
        if hasFailed { return .error(retry: { await load() }) }
        return hasLoaded ? .empty : .loading
    }

    private func load() async {
        let read = await store.loadProcedures()
        hasFailed = !read
        hasLoaded = hasLoaded || read
    }
}

/// The visits of one calendar year, in the order they came.
struct VisitYearGroup: Identifiable, Equatable {
    let id: Int
    let title: String
    let visits: [Visit]

    static func groups(_ visits: [Visit], calendar: Calendar = .current) -> [VisitYearGroup] {
        var years: [Int] = []
        var byYear: [Int: [Visit]] = [:]
        for visit in visits {
            let year = calendar.component(.year, from: visit.occurredAt)
            if byYear[year] == nil { years.append(year) }
            byYear[year, default: []].append(visit)
        }
        return years.map { VisitYearGroup(id: $0, title: String($0), visits: byYear[$0] ?? []) }
    }
}
