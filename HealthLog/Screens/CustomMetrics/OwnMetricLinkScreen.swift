import SwiftUI

/// The page of an own metric reached from outside the list (a widget, dev
/// #369): the list may not be loaded yet, or the metric may be gone.
struct OwnMetricLinkScreen: View {
    let store: CustomMetricsStore
    let route: OwnMetricRoute

    @State private var hasAsked = false
    /// The form of a "log" link, once per opening.
    @State private var logs = false
    @State private var hasOpenedForm = false

    private var metric: CustomMetricDTO? {
        store.metric(id: route.id)
    }

    private var phase: HLLoadPhase {
        guard hasAsked, !store.isLoading else { return .loading }
        return store.lastError == nil ? .empty : .error(retry: { await store.load() })
    }

    var body: some View {
        Group {
            if metric != nil {
                CustomMetricDetailScreen(store: store, metricID: route.id)
            } else {
                HLPage {
                    HLStateContainer(phase) {
                        HLSkeleton(.rect, height: 120, cornerRadius: HLRadius.card)
                    } empty: {
                        HLEmptyState(
                            icon: "chart.line.uptrend.xyaxis",
                            title: "customMetric.link.gone",
                            message: "customMetric.link.gone.message"
                        )
                    } content: {
                        EmptyView()
                    }
                }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .task {
            if metric == nil { await store.load() }
            hasAsked = true
            openFormOnce()
        }
        // The list may come from another reader, or after "try again".
        .onChange(of: metric?.id) { openFormOnce() }
        .sheet(isPresented: $logs) {
            if let metric { CustomMetricEntrySheet(store: store, metric: metric) }
        }
    }

    private func openFormOnce() {
        guard route.logs, !hasOpenedForm, metric != nil else { return }
        hasOpenedForm = true
        logs = true
    }
}
