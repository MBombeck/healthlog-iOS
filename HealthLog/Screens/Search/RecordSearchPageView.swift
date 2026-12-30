import SwiftUI

/// The page a search hit opens (#289): the detail page its own list
/// opens, reached without the list.
struct RecordSearchPageView: View {
    let page: RecordSearchPage
    @Environment(\.appContainer) private var container
    @Environment(AuthStore.self) private var authStore: AuthStore?

    var body: some View {
        switch page {
        case let .record(link):
            RelatedRecordDestination(link: link)
        case let .labMarker(id, name):
            if let store = container?.labsStore {
                RecordSearchMarkerPage(store: store, markerID: id, name: name)
            }
        case let .imagingExam(id):
            if let store = container?.imagingStore {
                ImagingExamDetailScreen(store: store, examID: id, permissions: ImagingPermissions(active: authStore?.activeSharedRecord))
            }
        case let .workout(id):
            RecordSearchWorkoutPage(id: id)
        case .moodHistory:
            MoodHistoryScreen()
        case let .area(area):
            SidebarDestinationScreen(destination: area)
        }
    }
}

/// A lab marker's page. The labs are read first when they have not been open
/// yet: the page takes the marker's unit, range and newest reading from them.
private struct RecordSearchMarkerPage: View {
    let store: LabsStore
    let markerID: String?
    let name: String
    @State private var isReady = false

    /// The marker as the labs list has it: by its id, else by the name the
    /// report printed.
    private var entry: LabsStore.MarkerIndexEntry? {
        if let markerID { return store.markerIndex.first { $0.biomarkerId == markerID } }
        return store.markerIndex.first { $0.analyte.caseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        Group {
            if let entry {
                page(analyte: entry.analyte, id: entry.biomarkerId, latest: entry.latest)
            } else if isReady {
                page(analyte: name, id: markerID, latest: nil)
            } else {
                HLInlineProgress()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .hlScreenBackground()
                    .navigationTitle(Text(verbatim: name))
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            if entry == nil { await store.load() }
            isReady = true
        }
    }

    private func page(analyte: String, id: String?, latest: LabResultDTO?) -> some View {
        BiomarkerDetailScreen(
            store: store,
            analyte: analyte,
            biomarker: id.flatMap { id in store.biomarkers.first { $0.id == id } },
            overviewLatest: latest
        )
    }
}

/// A workout's page. It takes the workout as its list has it, so that one is
/// read first.
private struct RecordSearchWorkoutPage: View {
    let id: String
    @Environment(\.appContainer) private var container
    @State private var workout: WorkoutListEntryDTO?
    /// What the read came to; `nil` until it answered.
    @State private var answer: RecordRefreshResult?

    var body: some View {
        if let workout {
            WorkoutDetailView(workout: workout)
        } else {
            HLPage {
                RecordUnreadState(
                    answer: answer,
                    icon: MoreScreen.Layout.workoutsRow.icon,
                    goneTitle: "related.open.notFound.title",
                    goneIdentifier: "search.workout.notFound",
                    retry: load
                )
            }
            .navigationTitle(Text("Workouts"))
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
        }
    }

    private func load() async {
        guard let container else { return }
        do {
            workout = try await container.serverStatsRepos.workouts.workout(id: id)
        } catch HLError.server(404, _, _) {
            answer = .gone
        } catch {
            guard !Task.isCancelled else { return }
            answer = .failed
        }
    }
}
