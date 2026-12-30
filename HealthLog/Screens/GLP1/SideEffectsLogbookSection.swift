import SwiftUI

/// Renders the side-effects logbook section: a summary chip row, a
/// grouped per-day list, and a log-entry sheet.
///
/// **MDR boundary:** journal-only copy. No "if X then do Y", no severity
/// thresholds that trigger clinical action recommendations. The summary
/// chip is purely a quantitative read-out of what the user has logged.
public struct SideEffectsLogbookSection: View {
    @State private var store: SideEffectsLogbookStore
    /// Opens the add sheet. The sheet lives on `GLP1DetailStack`, which stays
    /// on screen when this section swaps between its add row and its full form.
    private let onAdd: () -> Void
    /// The entry waiting for the delete confirmation.
    /// With nothing logged the section is one row in the GLP-1
    /// stack's shared "add" card (``GLP1DetailStack``).
    private let showsAddRowOnly: Bool

    public init(store: SideEffectsLogbookStore, showsAddRowOnly: Bool = false, onAdd: @escaping () -> Void) {
        _store = State(initialValue: store)
        self.onAdd = onAdd
        self.showsAddRowOnly = showsAddRowOnly
    }

    public var body: some View {
        Group {
            if showsAddRowOnly {
                GLP1AddRow(title: "Log side effect", systemImage: "list.bullet.rectangle", identifier: "glp1.add.sideEffect") { onAdd() }
            } else {
                // The page's gap, so the header keeps its own room.
                VStack(alignment: .leading, spacing: HLLayout.cardGap) {
                    header
                    content
                }
            }
        }
        // Each row's delete asks first; the question hangs here, not on the menu.
        .hlDeleteConfirmation()
    }

    private var header: some View {
        HLSectionHeader("Side effects", rank: .area)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: HLSpace.md) {
            if !store.entries.isEmpty {
                summaryChips
            }
            // Logging comes first in the logbook, as a row with the plus in
            // front (Z18); the days follow.
            HLCard(layout: .rows) {
                HLSettingsActionRow(title: "Log side effect", presents: .create) { onAdd() }
                    .accessibilityIdentifier("glp1.sideEffect.add")
            }
            logbookList
        }
        // The day headers keep their room above and below in this stack.
        .hlContainerGap(HLSpace.md)
    }

    private var summaryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: HLSpace.sm) {
                ForEach(store.summaryByKind, id: \.kind) { row in
                    HLBadge(
                        String(
                            format: String(localized: "%@ · %dx"),
                            SideEffectsLogbookSection.kindLabel(row.kind),
                            row.count
                        ),
                        tone: SideEffectsLogbookSection.severityTone(weight: row.weight, count: row.count)
                    )
                }
            }
            .padding(.horizontal, HLSpace.hair)
        }
    }

    /// One header per day and the day's entries as rows of one card.
    private var logbookList: some View {
        ForEach(store.entriesByDay, id: \.day) { group in
            HLSectionHeader(verbatim: Self.dayLabel(group.day))
            HLCard(layout: .rows) {
                ForEach(group.rows, id: \.id) { row in
                    LogRow(row: row, delete: deleteAction(id: row.id))
                }
            }
        }
    }

    private func deleteAction(id: String) -> HLDeleteAction {
        .confirmed(title: "Delete entry?", message: "The history entry will be removed. This action cannot be undone.") {
            await store.delete(id: id)
        }
    }

    static func dayLabel(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) {
            return String(localized: "Today")
        }
        if Calendar.current.isDateInYesterday(day) {
            return String(localized: "Yesterday")
        }
        return HLDateFormat.date(day, style: .abbreviated)
    }

    /// The web's entry names (`medications.sideEffects.entries.*`).
    static func kindLabel(_ kind: SideEffectKind) -> String {
        guard let key = kindLabelKeys[kind] else { return String(localized: "glp1.sideEffect.kind.unknown") }
        return String(localized: key)
    }

    private static let kindLabelKeys: [SideEffectKind: String.LocalizationValue] = [
        .nausea: "glp1.sideEffect.entry.nausea",
        .vomiting: "glp1.sideEffect.entry.vomiting",
        .diarrhea: "glp1.sideEffect.entry.diarrhea",
        .constipation: "glp1.sideEffect.entry.constipation",
        .abdominalPain: "glp1.sideEffect.entry.abdominalPain",
        .hypoglycemiaSymptoms: "glp1.sideEffect.entry.hypoglycemiaSymptoms",
        .dehydration: "glp1.sideEffect.entry.dehydration",
        .anorexia: "glp1.sideEffect.entry.anorexia",
        .electrolyteFatigue: "glp1.sideEffect.entry.electrolyteFatigue",
        .injectionRedness: "glp1.sideEffect.entry.injectionRedness",
        .injectionSwelling: "glp1.sideEffect.entry.injectionSwelling",
        .injectionBruising: "glp1.sideEffect.entry.injectionBruising",
        .injectionInduration: "glp1.sideEffect.entry.injectionInduration",
        .brainFog: "glp1.sideEffect.entry.brainFog",
        .dizziness: "glp1.sideEffect.entry.dizziness",
        .headache: "glp1.sideEffect.entry.headache",
        .lowMood: "glp1.sideEffect.entry.lowMood",
        .lowEnergy: "glp1.sideEffect.entry.lowEnergy",
        .earlySatiety: "glp1.sideEffect.entry.earlySatiety",
        .gastroparesisLike: "glp1.sideEffect.entry.gastroparesisLike",
        .dysgeusia: "glp1.sideEffect.entry.dysgeusia",
        .gallbladderDiscomfort: "glp1.sideEffect.entry.gallbladderDiscomfort"
    ]

    /// The web's category names (`medications.sideEffects.categories.*`).
    static func categoryLabel(_ category: SideEffectKind.Category) -> String {
        switch category {
        case .gastrointestinal: String(localized: "glp1.sideEffect.category.gi")
        case .metabolic: String(localized: "glp1.sideEffect.category.metabolic")
        case .injectionSite: String(localized: "glp1.sideEffect.category.injectionSite")
        case .cognitive: String(localized: "glp1.sideEffect.category.cognitive")
        case .glp1Specific: String(localized: "glp1.sideEffect.category.glp1Specific")
        }
    }

    /// Tone for the summary chip, from the average on the 1 to 5 scale.
    /// Quantitative only ("higher weighted severity = redder"), no clinical
    /// interpretation: from "significant" on a warning, from "severe" on red.
    static func severityTone(weight: Int, count: Int) -> HLBadge.Tone {
        guard count > 0 else { return .neutral }
        let average = Double(weight) / Double(count)
        if average >= 4 { return .critical }
        if average >= 3 { return .warning }
        return .neutral
    }

    /// The severity (1 to 5) as the row's status; an unknown grade shows none.
    static func severityStatus(_ severity: Int) -> HLRowStatus? {
        let tone: HLBadge.Tone
        switch severity {
        case 4, 5: tone = .critical
        case 3: tone = .warning
        case 1, 2: tone = .info
        default: return nil
        }
        return HLRowStatus(severityLabel(severity), tone: tone)
    }

    /// The web's five steps (`medications.sideEffects.severity.*`).
    static func severityLabel(_ severity: Int) -> String {
        switch severity {
        case 1: String(localized: "glp1.sideEffect.severity.mild")
        case 2: String(localized: "glp1.sideEffect.severity.moderate")
        case 3: String(localized: "glp1.sideEffect.severity.significant")
        case 4: String(localized: "glp1.sideEffect.severity.severe")
        case 5: String(localized: "glp1.sideEffect.severity.verySevere")
        default: String(localized: "—")
        }
    }
}

// MARK: - Row

private struct LogRow: View {
    let row: SideEffectEntrySnapshot
    let delete: HLDeleteAction

    var body: some View {
        HLRow(
            title: Text(verbatim: label),
            detail: HLRowDetail.text([
                HLTimeFormat.time(row.loggedAt),
                row.note?.replacingOccurrences(of: "\n", with: " ")
            ]),
            status: SideEffectsLogbookSection.severityStatus(row.likertSeverity)
        )
        .glp1RowActions(delete: delete)
    }

    private var label: String {
        if let kind = row.kind {
            return SideEffectsLogbookSection.kindLabel(kind)
        }
        return String(localized: "Unknown")
    }
}

// MARK: - Log sheet

struct SideEffectLogSheet: View {
    /// The groups the picker offers (``SideEffectKind/Category/offered(for:)``).
    let categories: [SideEffectKind.Category]
    /// Saves the entry; `nil` means saved, otherwise the sheet stays open and
    /// shows the failure.
    let onSave: (Date, SideEffectKind, Int, String?) async -> HLError?

    @State private var loggedAt: Date
    @State private var kind: SideEffectKind = .nausea
    @State private var severity: Double = 1
    @State private var note: String = ""
    @State private var saveGate = FormSaveGate()
    /// The last `/api/version` keys: ``SideEffectKind/headache`` is offered
    /// only while the server lists `medication.side-effect-headache`.
    /// Observed through ``ObservedDefaultsString``, not `@AppStorage`: the
    /// dotted key ran the sheet on every write to the user defaults.
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    private let openedAt: Date

    init(
        categories: [SideEffectKind.Category] = SideEffectKind.Category.allCases,
        onSave: @escaping (Date, SideEffectKind, Int, String?) async -> HLError?
    ) {
        self.categories = categories
        self.onSave = onSave
        let now = Date.now
        openedAt = now
        _loggedAt = State(initialValue: now)
    }

    private var isDirty: Bool {
        !Calendar.current.isDate(loggedAt, equalTo: openedAt, toGranularity: .minute)
            || kind != .nausea
            || Int(severity) != 1
            || !note.isEmpty
    }

    var body: some View {
        HLSheetScaffold(
            "glp1.sideEffect.sheet.title",
            action: .add { await save() },
            isDirty: isDirty,
            confirmIdentifier: "glp1.sheet.save"
        ) {
            Form {
                Section {
                    DatePicker(
                        selection: $loggedAt,
                        displayedComponents: [.date, .hourAndMinute]
                    ) {
                        HLRowTitle("Date")
                    }
                } header: {
                    HLSectionHeader("When")
                }
                .hlFormRowSurface()
                Section {
                    Picker(selection: $kind) {
                        // The web's five groups, each with its entries.
                        ForEach(categories, id: \.self) { category in
                            Section(SideEffectsLogbookSection.categoryLabel(category)) {
                                ForEach(
                                    category.pickerKinds(
                                        headacheOffered: ServerFeatureKeys.isOpen(.sideEffectHeadache, in: featureKeys)
                                    ),
                                    id: \.self
                                ) { kind in
                                    Text(SideEffectsLogbookSection.kindLabel(kind)).tag(kind)
                                }
                            }
                        }
                    } label: {
                        HLRowTitle("Type")
                    }
                } header: {
                    HLSectionHeader("What")
                }
                .hlFormRowSurface()
                Section {
                    VStack(alignment: .leading, spacing: HLSpace.xs) {
                        Slider(
                            value: $severity,
                            in: 1 ... 5,
                            step: 1
                        )
                        Text(SideEffectsLogbookSection.severityLabel(Int(severity)))
                            .hlText(.rowSubtitle)
                    }
                } header: {
                    HLSectionHeader("Severity")
                }
                .hlFormRowSurface()
                Section {
                    TextField(String(localized: "Optional"), text: $note, axis: .vertical)
                        .lineLimit(3 ... 6)
                } header: {
                    HLSectionHeader("Note")
                }
                .hlFormRowSurface()
                if let error = saveGate.error {
                    Section { HLFormErrorText(error.userFacingDescription) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            // Its own key: between "Abbrechen" and "Speichern" the
            // German "Nebenwirkung erfassen" was cut.
        }
    }

    /// `true` once the entry went out and the sheet may close.
    private func save() async -> Bool {
        let cleaned = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return await saveGate.submit {
            await onSave(loggedAt, kind, Int(severity), cleaned.isEmpty ? nil : cleaned)
        }
    }
}
