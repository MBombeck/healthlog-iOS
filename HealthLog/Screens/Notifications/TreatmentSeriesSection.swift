import SwiftUI

/// One series on a navigation path (a card tap, or the push
/// `/checkups?series=<id>`).
struct TreatmentSeriesRoute: Hashable {
    let id: String
}

/// **Server 1.50 B (#195)**: "Behandlungsserien" on Vorsorge, the web's
/// `TreatmentSeriesSection`: a heading with "Neue Serie" and one card per
/// series, open ones first as the server orders them. A card opens the
/// series with its sessions.
///
/// Shown only when the server answered the list. Against 1.49 the read is a
/// 404 and the page stays as it was; the read also teaches
/// ``TreatmentSeriesCapability`` that the route exists.
///
/// Like ``NextVisitSection`` it wraps a part of the page that is always on
/// screen (the sync footer), so the read has a view to hang on without the
/// section adding a gap of its own while it shows nothing.
struct TreatmentSeriesSection<PageContent: View>: View {
    @ViewBuilder let pageContent: () -> PageContent

    @Environment(\.appContainer) private var appContainer
    @State private var model: TreatmentSeriesListModel?
    @State private var creating = false
    /// Bumped after a write, so the list reads again.
    @State private var revision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            content
            pageContent()
        }
        .hlFreshTask(id: revision) {
            guard let model = resolvedModel() else { return false }
            return await model.load()
        }
        .sheet(isPresented: $creating, onDismiss: { revision += 1 }, content: createSheet)
    }

    @ViewBuilder
    private var content: some View {
        if case let .loaded(series) = model?.phase {
            VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                HLSectionHeader("series.heading", rank: .area) {
                    HLLinkButton("series.add", systemImage: "plus") { creating = true }
                        .accessibilityIdentifier("series.add")
                }
                ForEach(series) { row in
                    TreatmentSeriesCard(series: row)
                        .hlRowLink(value: TreatmentSeriesRoute(id: row.id))
                        .accessibilityIdentifier("series.card.\(row.id)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("series.section")
        }
    }

    @ViewBuilder
    private func createSheet() -> some View {
        if let repository {
            TreatmentSeriesSheet(repository: repository, editing: nil) { _ in }
        }
    }

    private var repository: TreatmentSeriesRepository? {
        appContainer.map { TreatmentSeriesRepository(api: $0.api) }
    }

    private func resolvedModel() -> TreatmentSeriesListModel? {
        if let model { return model }
        guard let repository else { return nil }
        let created = TreatmentSeriesListModel(repository: repository)
        model = created
        return created
    }
}

/// One series, as the web's card: its name and status, the progress with
/// its bar, who gives it, and the next session or the last valid day.
struct TreatmentSeriesCard: View {
    let series: TreatmentSeriesDTO

    var body: some View {
        HLCard(object: Text(verbatim: TreatmentSeriesWording.title(series.title))) {
            TreatmentSeriesStatusBadge(status: series.status)
        } content: {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                TreatmentSeriesProgress(series: series)
                if let performer = series.performer?.displayName {
                    Text(verbatim: performer)
                        .hlText(.rowTitle)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                }
                if let meta = TreatmentSeriesWording.meta(series) {
                    Text(verbatim: meta)
                        .hlText(.rowSubtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The status pill of a series, in the web's tone.
struct TreatmentSeriesStatusBadge: View {
    let status: TreatmentSeriesStatus

    var body: some View {
        if let text = TreatmentSeriesWording.status(status) {
            HLBadge(text, tone: TreatmentSeriesWording.tone(status))
        }
    }
}

/// "4 von 6" and the bar beside it; an open-ended series has no bar.
struct TreatmentSeriesProgress: View {
    let series: TreatmentSeriesDTO

    var body: some View {
        let done = series.sessions?.done ?? 0
        let text = TreatmentSeriesWording.progress(done: done, planned: series.plannedSessions)
        HStack(spacing: HLSpace.md) {
            Text(verbatim: text)
                .hlText(.rowValue)
                .monospacedDigit()
                .fixedSize()
            if let fraction = TreatmentSeriesWording.progressFraction(done: done, planned: series.plannedSessions) {
                ProgressView(value: fraction)
                    .tint(HLChartTints.series)
                    .accessibilityLabel(Text(verbatim: text))
            }
        }
    }
}
