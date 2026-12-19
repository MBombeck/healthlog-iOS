import SwiftUI

/// **Server 1.50 B (#195)**: start or edit a treatment series, with the
/// fields of the schema in the web form's order: name, sessions, kind,
/// start, valid until, ordered by, given by, condition, note.
///
/// "Ordered by" and "given by" list the address book (`GET
/// /api/practitioners`), the condition lists the illness journal; a picker
/// whose list cannot be read stays away, and an edit then leaves its value as
/// it is (the patch sends only what changed). Ending and reopening sit on the
/// series page, as `endedOn` is its own action there.
///
/// On a server with `care.treatment-series-conditions` (1.51, #239) the
/// conditions are a multiple choice, the circles the document's condition
/// links use, and the set goes as `episodeIds`; an older server keeps the
/// one-condition picker and `episodeId`.
struct TreatmentSeriesSheet: View {
    let repository: TreatmentSeriesRepository
    let editing: TreatmentSeriesDTO?
    let onSaved: (TreatmentSeriesDTO) -> Void
    /// Read once per sheet: a key arriving mid-edit must not switch the body.
    private let multipleConditions: Bool

    @Environment(\.appContainer) private var appContainer
    @State private var draft: TreatmentSeriesDraft
    @State private var baseline: TreatmentSeriesDraft
    @State private var saveError: String?
    @State private var practitioners: [SeriesPractitioner] = []
    @State private var conditions: [IllnessEpisodeDTO] = []
    @FocusState private var titleFocused: Bool

    init(repository: TreatmentSeriesRepository, editing: TreatmentSeriesDTO?, onSaved: @escaping (TreatmentSeriesDTO) -> Void) {
        self.repository = repository
        self.editing = editing
        self.onSaved = onSaved
        multipleConditions = ServerFeatureKeys.isOpen(.treatmentSeriesConditions)
        let start = TreatmentSeriesDraft(editing: editing)
        _draft = State(initialValue: start)
        _baseline = State(initialValue: start)
    }

    var body: some View {
        // The web heads an edit with the series' own name.
        if let editing {
            HLSheetScaffold(
                verbatim: TreatmentSeriesWording.title(editing.title),
                action: .save(isEnabled: draft.isValid) { await save() },
                isDirty: draft != baseline
            ) { form }
        } else {
            HLSheetScaffold(
                "series.createTitle",
                action: .add(isEnabled: draft.isValid) { await save() },
                isDirty: draft != baseline
            ) { form }
        }
    }

    private var form: some View {
        Form {
            Group {
                Section("series.form.title") {
                    TextField("series.form.titlePlaceholder", text: $draft.title)
                        .focused($titleFocused)
                        .accessibilityIdentifier("series.form.title")
                }
                countSection
                whenSection
                peopleSection
                if multipleConditions, !conditions.isEmpty {
                    conditionsSection
                }
                Section("series.form.note") {
                    TextField("series.form.note", text: $draft.note, axis: .vertical)
                        .lineLimit(2 ... 5)
                        .accessibilityIdentifier("series.form.note")
                }
                if let saveError {
                    Section { HLFormErrorText(saveError) }
                }
            }
            .hlFormRowSurface()
        }
        .hlPageMargins()
        .task {
            try? await Task.sleep(for: HLSheet.focusDelay)
            if editing == nil { titleFocused = true }
        }
        .task { await loadChoices() }
    }

    private var countSection: some View {
        Section {
            HLSettingsToggleRow(
                title: "series.form.openEnded",
                description: nil,
                isOn: Binding(
                    get: { draft.plannedSessions == nil },
                    set: { draft.plannedSessions = $0 ? nil : (baseline.plannedSessions ?? 6) }
                ),
                accessibilityID: "series.form.openEnded"
            )
            if let planned = draft.plannedSessions {
                Stepper(
                    value: Binding(get: { planned }, set: { draft.plannedSessions = $0 }),
                    in: TreatmentSeriesDraft.plannedRange
                ) {
                    HStack {
                        HLRowTitle("series.form.plannedSessions")
                        Spacer(minLength: HLSpace.sm)
                        Text(verbatim: planned.formatted()).hlText(.rowValue)
                    }
                }
                .accessibilityIdentifier("series.form.planned")
            }
            Picker(selection: $draft.kind) {
                ForEach(TreatmentSeriesKind.all, id: \.self) { Text(verbatim: TreatmentSeriesWording.kind($0)).tag($0) }
            } label: {
                HLRowTitle("visit.form.kind")
            }
        }
    }

    private var whenSection: some View {
        Section {
            DatePicker(selection: $draft.startsOn, displayedComponents: .date) {
                HLRowTitle("series.form.startsOn")
            }
            HLSettingsToggleRow(
                title: "series.form.validUntil",
                description: nil,
                isOn: Binding(
                    get: { draft.validUntil != nil },
                    set: { draft.validUntil = $0 ? (baseline.validUntil ?? Self.defaultValidUntil(from: draft.startsOn)) : nil }
                ),
                accessibilityID: "series.form.hasValidUntil"
            )
            if let until = draft.validUntil {
                DatePicker(
                    selection: Binding(get: { until }, set: { draft.validUntil = $0 }),
                    in: draft.startsOn...,
                    displayedComponents: .date
                ) {
                    HLRowTitle("series.form.validUntil")
                }
            }
        }
    }

    @ViewBuilder
    private var peopleSection: some View {
        if !practitioners.isEmpty || (!multipleConditions && !conditions.isEmpty) {
            Section {
                if !practitioners.isEmpty {
                    practitionerPicker("series.prescriber", selection: $draft.prescriberId)
                    practitionerPicker("series.performer", selection: $draft.performerId)
                }
                if !multipleConditions, !conditions.isEmpty {
                    Picker(selection: $draft.episodeId) {
                        Text("series.form.seriesNone").tag(nil as String?)
                        ForEach(conditions) { Text(verbatim: $0.label).tag(Optional($0.id)) }
                    } label: {
                        HLRowTitle("series.condition")
                    }
                }
            }
        }
    }

    /// Several conditions at once, in the order they were chosen.
    private var conditionsSection: some View {
        Section("Conditions") {
            ForEach(conditions) { episode in
                HLChoiceRow(
                    title: Text(verbatim: episode.label),
                    isSelected: draft.episodeIds.contains(episode.id),
                    mode: .multiple
                ) {
                    draft.toggleCondition(episode.id)
                }
                .accessibilityIdentifier("series.form.condition.\(episode.id)")
            }
        }
    }

    private func practitionerPicker(_ title: LocalizedStringKey, selection: Binding<String?>) -> some View {
        Picker(selection: selection) {
            Text("series.form.seriesNone").tag(nil as String?)
            ForEach(practitioners) { person in
                Text(verbatim: person.displayName ?? "").tag(Optional(person.id))
            }
        } label: {
            HLRowTitle(title)
        }
    }

    /// The web leaves "valid until" empty; switched on, it starts a quarter
    /// after the start, the usual life of a prescription, for the person to
    /// set.
    nonisolated static func defaultValidUntil(from start: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .month, value: 3, to: start) ?? start
    }

    private func loadChoices() async {
        if let list = try? await repository.practitioners() {
            practitioners = Self.withKept(list, editing?.prescriber, editing?.performer)
        }
        if let illness = appContainer?.illnessRepo, let episodes = try? await illness.episodes() {
            conditions = episodes
        }
    }

    /// The people the series names stay choosable even past the first page
    /// of the address book.
    nonisolated static func withKept(_ list: [SeriesPractitioner], _ kept: SeriesPractitioner?...) -> [SeriesPractitioner] {
        var out = list
        for person in kept.compactMap(\.self) where !out.contains(where: { $0.id == person.id }) {
            out.append(person)
        }
        return out
    }

    private func save() async -> Bool {
        saveError = nil
        do {
            let saved: TreatmentSeriesDTO
            if let editing {
                let patch = draft.patch(against: editing, multipleConditions: multipleConditions)
                guard !patch.isEmpty else { return true }
                saved = try await repository.update(id: editing.id, patch)
            } else {
                saved = try await repository.create(draft.createBody(multipleConditions: multipleConditions))
            }
            onSaved(saved)
            return true
        } catch {
            // A condition gone meanwhile: nothing was written, the sheet
            // stays open with the choice to correct.
            saveError = TreatmentSeriesRefusal.isConditionNotFound(error)
                ? String(localized: "series.conditionNotFound")
                : String(localized: "series.saveFailed")
            return false
        }
    }
}
