import SwiftUI

/// **Server 1.50 B (#195)**: record or edit a visit as a session of a
/// treatment series: when, how it went (the web's four statuses) and which
/// series (`seriesId`, "Keine" takes it out). The app has no visit editor of
/// its own; this sheet carries only what a session needs, so an edit sends
/// only those fields and leaves the visit's other columns alone.
///
/// A series deleted elsewhere while the sheet is open answers 404
/// `encounter.series-not-found`: the sheet says so calmly, reads the series
/// again and lets the person choose another or none.
struct SeriesVisitSheet: View {
    let repository: TreatmentSeriesRepository
    let editing: EncounterDTO?
    /// The kind a new session is filed as: the series' own.
    let kind: String?

    @State private var draft: SeriesVisitDraft
    @State private var baseline: SeriesVisitDraft
    @State private var saveError: String?
    @State private var choices: [TreatmentSeriesDTO] = []
    /// One key per new visit, kept across retries, so a second tap lands once.
    @State private var idempotencyKey = IdempotencyKey()

    init(repository: TreatmentSeriesRepository, editing: EncounterDTO?, seriesId: String?, kind: String?) {
        self.repository = repository
        self.editing = editing
        self.kind = kind
        let start = editing.map(SeriesVisitDraft.init(editing:)) ?? SeriesVisitDraft(newIn: seriesId)
        _draft = State(initialValue: start)
        _baseline = State(initialValue: start)
    }

    var body: some View {
        HLSheetScaffold(
            editing == nil ? "visit.form.createTitle" : "visit.form.editTitle",
            action: editing == nil
                ? .add { await save() }
                : .save(isEnabled: draft != baseline) { await save() },
            isDirty: draft != baseline
        ) {
            Form {
                Group {
                    Section {
                        DatePicker(selection: $draft.occurredAt, displayedComponents: [.date, .hourAndMinute]) {
                            HLRowTitle("visit.form.date")
                        }
                        Picker(selection: $draft.status) {
                            ForEach(SeriesVisitDraft.statuses, id: \.self) { status in
                                Text(verbatim: TreatmentSeriesWording.visitStatus(status) ?? status).tag(status)
                            }
                        } label: {
                            HLRowTitle("visit.form.status")
                        }
                        .accessibilityIdentifier("series.visit.status")
                        Picker(selection: $draft.seriesId) {
                            Text("series.form.seriesNone").tag(nil as String?)
                            ForEach(Self.options(choices, keeping: editing?.series)) { option in
                                Text(verbatim: option.title).tag(Optional(option.id))
                            }
                        } label: {
                            HLRowTitle("series.form.series")
                        }
                        .accessibilityIdentifier("series.visit.series")
                    }
                    if let saveError {
                        Section { HLFormErrorText(saveError) }
                            .accessibilityIdentifier("series.visit.error")
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
            .task { await loadChoices() }
        }
    }

    struct Option: Identifiable, Equatable {
        let id: String
        let title: String
    }

    /// The series to choose from, open ones first as the server lists them,
    /// plus the visit's own series should it be missing from the list.
    nonisolated static func options(_ series: [TreatmentSeriesDTO], keeping current: EncounterSeriesRef?) -> [Option] {
        var out = series.map { Option(id: $0.id, title: TreatmentSeriesWording.title($0.title)) }
        if let current, !out.contains(where: { $0.id == current.id }) {
            out.insert(Option(id: current.id, title: TreatmentSeriesWording.title(current.title)), at: 0)
        }
        return out
    }

    private func loadChoices() async {
        if let list = try? await repository.list() { choices = list }
    }

    private func save() async -> Bool {
        saveError = nil
        do {
            if let editing {
                let patch = draft.patch(against: editing)
                guard !patch.isEmpty else { return true }
                _ = try await repository.updateVisit(id: editing.id, patch)
            } else {
                _ = try await repository.createVisit(draft.createBody(kind: kind), idempotencyKey: idempotencyKey)
            }
            return true
        } catch {
            saveError = TreatmentSeriesWording.visitSaveError(error)
            if TreatmentSeriesRefusal.isSeriesNotFound(error) {
                // The series is gone: read the list again and drop the choice.
                await loadChoices()
                if let id = draft.seriesId, !choices.contains(where: { $0.id == id }) { draft.seriesId = nil }
            }
            return false
        }
    }
}
