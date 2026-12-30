import SwiftUI

/// **Server 1.50 B (#195)**: start or edit a treatment series, with the
/// fields of the schema in the web form's order: name, sessions, kind,
/// start, valid until, ordered by, given by, condition, note.
///
/// "Ordered by" and "given by" choose from the address book, where an entry
/// can be added on the way (``PractitionerPickerRow``); the condition lists
/// the illness journal. A condition list that cannot be read stays away, and
/// an edit then leaves its value as it is (the patch sends only what changed). Ending and reopening sit on the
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
    @State private var filing = RecordFiling<TreatmentSeriesWrite, TreatmentSeriesDTO>()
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

    private var peopleSection: some View {
        Section {
            PractitionerPickerRow(title: "series.prescriber", selection: $draft.prescriberId, current: editing?.prescriber) {
                draft.forgetPractitioner($0, editing: editing)
            }
            PractitionerPickerRow(title: "series.performer", selection: $draft.performerId, current: editing?.performer) {
                draft.forgetPractitioner($0, editing: editing)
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

    /// The web leaves "valid until" empty; switched on, it starts a quarter
    /// after the start, the usual life of a prescription, for the person to
    /// set.
    nonisolated static func defaultValidUntil(from start: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .month, value: 3, to: start) ?? start
    }

    private func loadChoices() async {
        if let illness = appContainer?.illnessRepo, let episodes = try? await illness.episodes() {
            conditions = episodes
        }
    }

    private func save() async -> Bool {
        saveError = nil
        if let editing {
            let patch = draft.patch(against: editing, multipleConditions: multipleConditions)
            guard !patch.isEmpty else { return true }
            return await finish { try await repository.update(id: editing.id, patch) }.map(report) ?? false
        }
        let saved = await filing.save(draft.createBody(multipleConditions: multipleConditions)) { body, attempt in
            await finish {
                try await attempt.send(body) { try await repository.create($0, idempotencyKey: $1) }
            }
        } amend: { landed in
            let patch = draft.patch(against: landed, multipleConditions: multipleConditions)
            guard !patch.isEmpty else { return landed }
            return await finish { try await repository.update(id: landed.id, patch) }
        }
        return saved.map(report) ?? false
    }

    private func report(_ saved: TreatmentSeriesDTO) -> Bool {
        onSaved(saved)
        return true
    }

    /// `nil` with ``saveError`` set when the write was refused or lost.
    private func finish(_ write: () async throws -> TreatmentSeriesDTO) async -> TreatmentSeriesDTO? {
        do {
            return try await write()
        } catch {
            // A condition gone meanwhile: nothing was written, the sheet
            // stays open with the choice to correct.
            saveError = TreatmentSeriesRefusal.isConditionNotFound(error)
                ? String(localized: "series.conditionNotFound")
                : String(localized: "series.saveFailed")
            return nil
        }
    }
}
