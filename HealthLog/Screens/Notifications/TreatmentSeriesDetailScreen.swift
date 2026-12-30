import SwiftUI

/// **Server 1.50 B (#195)**: one treatment series with its sessions, the
/// web sheet's read part as a page of its own (`treatment-series-sheet.tsx`,
/// `treatment-series-sessions.tsx`).
///
/// Top: the progress and the status, who gives it, since when and until
/// when, then the counts as the server resolved them (took place, booked,
/// cancelled, left), who ordered it, the condition and the note. Below: the
/// sessions, oldest first, each with "Sitzung 3 von 6". "Sitzung hinzufügen"
/// books or files one; a tap on a session edits it, both in the form every
/// visit has (``VisitSheet``).
/// Edit, end or reopen, and delete sit in the bar's menu. Nothing is counted
/// here: every number and every status is the server's.
struct TreatmentSeriesDetailScreen: View {
    let id: String

    @Environment(\.appContainer) private var appContainer
    @Environment(\.dismiss) private var dismiss
    @State private var series: TreatmentSeriesDTO?
    @State private var phase: HLLoadPhase = .loading
    @State private var sheet: Sheet?
    @State private var revision = 0
    @State private var actionError: String?

    enum Sheet: Identifiable {
        case edit(TreatmentSeriesDTO)
        case newSession(TreatmentSeriesDTO)
        case session(EncounterDTO)

        var id: String {
            switch self {
            case let .edit(series): "edit-\(series.id)"
            case let .newSession(series): "new-\(series.id)"
            case let .session(visit): "visit-\(visit.id)"
            }
        }
    }

    var body: some View {
        HLPage {
            HLStateContainer(phase) {
                HLSkeleton(.rect, height: 160, cornerRadius: HLRadius.card)
            } empty: {
                HLEmptyState(icon: "repeat", title: "series.gone")
                    .accessibilityIdentifier("series.detail.gone")
            } content: {
                if let series {
                    content(series)
                }
            }
        }
        .navigationTitle(Text(verbatim: TreatmentSeriesWording.title(series?.title)))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(actions)
        .task(id: revision) { await load() }
        .hlRefresh(in: .list) { await load() }
        .sheet(item: $sheet, onDismiss: { revision += 1 }, content: sheetContent)
        .hlDeleteConfirmation()
        .hlAcknowledgeAlert("Error", item: $actionError) { Text(verbatim: $0) }
    }

    @ViewBuilder
    private func content(_ series: TreatmentSeriesDTO) -> some View {
        summaryCard(series)
        sessions(series)
    }

    private func summaryCard(_ series: TreatmentSeriesDTO) -> some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.md) {
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.sm) {
                    TreatmentSeriesProgress(series: series)
                    Spacer(minLength: HLSpace.sm)
                    TreatmentSeriesStatusBadge(status: series.status)
                }
                if let summary = TreatmentSeriesWording.summary(series) {
                    Text(verbatim: summary)
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HLFactGroup {
                    if let sessions = series.sessions {
                        HLFactRow("visit.status.done", value: sessions.done.formatted())
                        HLFactRow("visit.status.planned", value: sessions.booked.formatted())
                        HLFactRow("visit.status.cancelled", value: sessions.cancelled.formatted())
                        if let remaining = sessions.remaining {
                            HLFactRow("series.facts.remaining", value: remaining.formatted())
                        }
                    }
                    if let prescriber = series.prescriber?.displayName {
                        HLFactRow("series.prescriber", value: prescriber)
                    }
                    // Every condition in the server's order; a redacted one
                    // shows nothing, as before.
                    let labels = series.conditions.compactMap(\.visibleLabel)
                    if labels.count == 1 {
                        HLFactRow("series.condition", value: labels[0])
                    } else if labels.count > 1 {
                        HLFactRow("Conditions", value: labels.formatted(.list(type: .and)))
                    }
                }
                if let note = series.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                    Text(verbatim: note)
                        .hlText(.prose)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("series.detail.summary")
    }

    @ViewBuilder
    private func sessions(_ series: TreatmentSeriesDTO) -> some View {
        HLSectionHeader("series.sessionsHeading", rank: .area) {
            // An ended series takes no more sessions (web: hidden once ended).
            if series.endedOn == nil {
                HLLinkButton("series.addSession", systemImage: "plus") { sheet = .newSession(series) }
                    .accessibilityIdentifier("series.detail.addSession")
            }
        }
        if !series.visits.isEmpty {
            HLCard(layout: .rows) {
                ForEach(series.visits) { visit in
                    HLRowButton { sheet = .session(visit) } label: {
                        HLRow(
                            title: Text(verbatim: HLDateFormat.dateTime(visit.occurredAt)),
                            detail: Self.statusLine(visit).map { Text(verbatim: $0) },
                            value: visit.series.flatMap(TreatmentSeriesWording.session).map { Text(verbatim: $0) }
                        )
                    }
                    .accessibilityIdentifier("series.detail.session.\(visit.id)")
                }
            }
            .accessibilityIdentifier("series.detail.sessions")
        }
    }

    /// The web names a session's status only when it did not take place.
    nonisolated static func statusLine(_ visit: EncounterDTO) -> String? {
        guard visit.status == "CANCELLED" || visit.status == "NO_SHOW" else { return nil }
        return TreatmentSeriesWording.visitStatus(visit.status)
    }

    private var actions: HLTabHeaderActions {
        guard let series else { return [] }
        return [
            .more(identifier: "series.detail.menu") {
                Button("Edit", systemImage: "pencil") { sheet = .edit(series) }
                // The web's "Serie beenden" / "Wieder öffnen": `endedOn`
                // today, or `null`.
                if series.endedOn == nil {
                    Button("series.end", systemImage: "checkmark.circle") { Task { await setEnded(true) } }
                } else {
                    Button("series.reopen", systemImage: "arrow.uturn.backward.circle") { Task { await setEnded(false) } }
                }
                HLDeleteMenuItem(.confirmed(title: "series.deleteTitle", message: "series.deleteDescription") {
                    await delete()
                })
            }
        ]
    }

    @ViewBuilder
    private func sheetContent(_ sheet: Sheet) -> some View {
        if let repository {
            switch sheet {
            case let .edit(series):
                TreatmentSeriesSheet(repository: repository, editing: series) { self.series = $0 }
            case let .newSession(series):
                if let visits = appContainer?.visitsStore {
                    VisitSheet(store: visits, target: .new(seriesId: series.id, kind: series.kind))
                }
            case let .session(visit):
                if let visits = appContainer?.visitsStore {
                    VisitSheet(store: visits, target: .edit(visit.id))
                }
            }
        }
    }

    private var repository: TreatmentSeriesRepository? {
        appContainer.map { TreatmentSeriesRepository(api: $0.api) }
    }

    private func load() async {
        guard let repository else { return }
        do {
            series = try await repository.series(id: id)
            phase = .loaded
        } catch {
            if case let HLError.server(status, _, _) = error, status == 404 {
                series = nil
                phase = .empty
            } else if series == nil {
                phase = .error(retry: { await load() })
            }
        }
    }

    private func setEnded(_ ended: Bool) async {
        guard let repository else { return }
        do {
            series = try await repository.update(id: id, TreatmentSeriesDraft.endBody(ended: ended))
            revision += 1
        } catch {
            actionError = String(localized: "series.saveFailed")
        }
    }

    private func delete() async {
        guard let repository else { return }
        do {
            try await repository.delete(id: id)
            dismiss()
        } catch {
            actionError = String(localized: "series.deleteFailed")
        }
    }
}
