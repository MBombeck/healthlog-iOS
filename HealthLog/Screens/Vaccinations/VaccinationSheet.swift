import SwiftUI

/// Log or edit a vaccination: one form with two titles, as on the web
/// (`vaccination-sheet.tsx`). The vaccine (a catalogue pick, an own vaccine
/// or the record's own words) and the day lead; dose, lot, practice and note
/// follow. The rarer fields, the series length and the injection site, wait
/// under the centred "Advanced" link. The batch expiry appears beside the lot
/// only when the server takes it (``VaccinationLotExpiry``).
///
/// Saving is optimistic (``VaccinationsStore``): the list shows the dose at
/// once. A refusal takes it back and the sheet stays open with the reason
/// and everything typed. A new dose keeps its idempotency key for the life
/// of the sheet, so a retry after a lost answer records it once.
struct VaccinationSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let store: VaccinationsStore
    /// `nil` logs a new dose.
    let dose: Vaccination?

    @State private var draft: VaccinationDraft
    @State private var initial: VaccinationDraft
    @State private var idempotencyKey = IdempotencyKey()
    @State private var saveError: String?
    @State private var showAdvanced: Bool
    @State private var customVaccines: [Vaccination.CustomVaccineRef] = []
    @State private var practitioners: [SeriesPractitioner] = []
    /// Read once when the sheet opens, so a dose saved meanwhile does not
    /// move the field.
    @State private var expiryKey: String?

    init(store: VaccinationsStore, dose: Vaccination?) {
        self.store = store
        self.dose = dose
        let start = VaccinationDraft(dose: dose)
        _draft = State(initialValue: start)
        _initial = State(initialValue: start)
        // An edit of a dose with a rare field shows it open.
        _showAdvanced = State(initialValue: dose?.seriesDoses != nil || dose?.site != nil)
        _expiryKey = State(initialValue: store.lotExpiryWriteKey())
    }

    private var isEditing: Bool {
        dose != nil
    }

    var body: some View {
        HLSheetScaffold(
            isEditing ? "vaccinations.editTitle" : "vaccinations.createTitle",
            action: isEditing
                ? .save(isEnabled: draft.canSave) { await save() }
                : .add(isEnabled: draft.canSave) { await save() },
            isDirty: draft != initial
        ) {
            Form {
                vaccineSection
                doseSection
                noteSection
                advancedSection
                if let saveError {
                    Section { HLFormErrorText(saveError) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .accessibilityIdentifier("vaccinations.sheet")
        }
        .task { await loadChoices() }
    }

    // MARK: - Sections

    private var vaccineSection: some View {
        Section {
            Picker(selection: $draft.choice) {
                Text("vaccinations.form.catalogNone").tag(VaccinationDraft.Choice.none)
                if !ownChoices.isEmpty {
                    Section {
                        ForEach(ownChoices) { own in
                            Text(verbatim: own.name).tag(VaccinationDraft.Choice.custom(own.id))
                        }
                    } header: {
                        Text("vaccinations.custom.title")
                    }
                }
                Section {
                    ForEach(catalogChoices, id: \.slug) { entry in
                        Text(verbatim: entry.name).tag(VaccinationDraft.Choice.catalog(entry.slug))
                    }
                } header: {
                    if !ownChoices.isEmpty { Text("vaccinations.custom.catalogGroup") }
                }
            } label: {
                HLRowTitle("vaccinations.form.catalogLabel")
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("vaccinations.field.vaccine")
            HLFormField("vaccinations.form.freeTextLabel") {
                TextField(
                    text: capped(\.vaccineName, VaccinationLimit.vaccineName),
                    prompt: Text("vaccinations.form.freeTextPlaceholder")
                ) { Text("vaccinations.form.freeTextLabel") }
                    .accessibilityIdentifier("vaccinations.field.name")
            }
            DatePicker(selection: $draft.day, in: VaccinationsPresentation.pickerRange(), displayedComponents: [.date]) {
                HLRowTitle("vaccinations.form.date")
            }
            .accessibilityIdentifier("vaccinations.field.date")
        } footer: {
            if !draft.canSave {
                Text("vaccinations.form.identityHint")
            }
        }
        .hlFormRowSurface()
    }

    private var doseSection: some View {
        Section {
            HLFormPicker(
                "vaccinations.form.doseNumber",
                selection: $draft.doseNumber,
                options: [nil] + VaccinationLimit.doseNumber.map(Optional.some)
            ) { number in
                number.map { Text($0, format: .number) } ?? Text("vaccinations.form.siteNone")
            }
            .accessibilityIdentifier("vaccinations.field.doseNumber")
            HLFormField("vaccinations.form.lot") {
                TextField(text: capped(\.lotNumber, VaccinationLimit.lotNumber), prompt: Text(verbatim: "")) {
                    Text("vaccinations.form.lot")
                }
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .accessibilityIdentifier("vaccinations.field.lot")
            }
            if expiryKey != nil {
                HLSettingsToggleRow(
                    title: "vaccinations.form.lotExpiry",
                    description: nil,
                    isOn: Binding(
                        get: { draft.lotExpiry != nil },
                        set: { draft.lotExpiry = $0 ? (initial.lotExpiry ?? draft.day) : nil }
                    ),
                    accessibilityID: "vaccinations.field.hasLotExpiry"
                )
                if let expiry = draft.lotExpiry {
                    DatePicker(
                        selection: Binding(get: { expiry }, set: { draft.lotExpiry = $0 }),
                        in: VaccinationsPresentation.expiryRange(),
                        displayedComponents: [.date]
                    ) {
                        HLRowTitle("vaccinations.form.lotExpiryDate")
                    }
                    .accessibilityIdentifier("vaccinations.field.lotExpiry")
                }
            }
            if !practitionerChoices.isEmpty {
                Picker(selection: $draft.practitionerId) {
                    Text("vaccinations.form.siteNone").tag(String?.none)
                    ForEach(practitionerChoices) { person in
                        Self.practitionerLabel(person).tag(String?.some(person.id))
                    }
                } label: {
                    HLRowTitle("vaccinations.form.practitioner")
                }
                .accessibilityIdentifier("vaccinations.field.practitioner")
            }
        }
        .hlFormRowSurface()
    }

    private var noteSection: some View {
        Section {
            HLFormField("vaccinations.form.note") {
                TextField(text: capped(\.note, VaccinationLimit.note), prompt: Text(verbatim: ""), axis: .vertical) {
                    Text("vaccinations.form.note")
                }
                .lineLimit(3 ... 8)
                .accessibilityIdentifier("vaccinations.field.note")
            }
        }
        .hlFormRowSurface()
    }

    /// The series length and the site wait behind the centred "Advanced"
    /// link under the cards and fold out in a card of their own beneath it.
    @ViewBuilder
    private var advancedSection: some View {
        Section {
            HLLinkButton("Advanced", isExpanded: showAdvanced) {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { showAdvanced.toggle() }
            }
            .accessibilityIdentifier("vaccinations.advanced")
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        }
        if showAdvanced {
            Section {
                HLFormPicker(
                    "vaccinations.form.seriesDoses",
                    selection: $draft.seriesDoses,
                    options: [nil] + VaccinationLimit.seriesDoses.map(Optional.some)
                ) { count in
                    count.map { Text($0, format: .number) } ?? Text("vaccinations.form.siteNone")
                }
                .accessibilityIdentifier("vaccinations.field.seriesDoses")
                HLFormPicker(
                    "vaccinations.form.site",
                    selection: $draft.site,
                    options: [nil] + VaccinationSite.allCases.map(Optional.some)
                ) { site in
                    site.map { Text(verbatim: $0.label) } ?? Text("vaccinations.form.siteNone")
                }
                .accessibilityIdentifier("vaccinations.field.site")
            }
            .hlFormRowSurface()
        }
    }

    // MARK: - Choices

    private var catalogChoices: [(slug: String, name: String)] {
        var entries = VaccineCatalog.sortedByName()
        // A slug this build does not know stays selectable as itself.
        if case let .catalog(slug) = initial.choice, !VaccineCatalog.isKnown(slug), let dose {
            entries.insert((slug, VaccinationsPresentation.title(dose)), at: 0)
        }
        return entries
    }

    /// The record's own vaccines, the dose's own one kept past a failed read.
    private var ownChoices: [Vaccination.CustomVaccineRef] {
        var list = customVaccines
        if let own = dose?.customVaccine, !list.contains(where: { $0.id == own.id }) {
            list.append(own)
        }
        return list
    }

    /// The address book, the dose's practice kept past its first page.
    private var practitionerChoices: [SeriesPractitioner] {
        var list = practitioners
        if let own = dose?.practitioner, !list.contains(where: { $0.id == own.id }) {
            list.append(SeriesPractitioner(id: own.id, name: own.name, specialty: own.specialty, practice: own.practice))
        }
        return list
    }

    /// Both lists are read when the sheet opens; a server without them, or
    /// a failed read, leaves the pickers to what the dose already names.
    private func loadChoices() async {
        let repository = store.repositoryForSheet
        async let own = try? repository.customVaccines()
        async let people = try? repository.practitioners()
        customVaccines = await own ?? []
        practitioners = await people ?? []
    }

    /// The doctor's name with the practice as the menu's second line, else
    /// the practice: the same words the dose page shows.
    static func practitionerLabel(_ person: SeriesPractitioner) -> some View {
        let lines = VaccinationsPresentation.practitionerLines(name: person.name, practice: person.practice)
        return VStack(alignment: .leading) {
            Text(verbatim: lines?.title ?? "")
            if let detail = lines?.detail {
                Text(verbatim: detail)
            }
        }
    }

    private func capped(_ path: WritableKeyPath<VaccinationDraft, String>, _ limit: Int) -> Binding<String> {
        Binding(
            get: { draft[keyPath: path] },
            set: { draft[keyPath: path] = VaccinationDraft.capped($0, at: limit) }
        )
    }

    // MARK: - Save

    /// `true` when the dose went out and the sheet may close.
    private func save() async -> Bool {
        saveError = nil
        let saved: Vaccination? = if let dose {
            if let patch = draft.patch(for: dose, expiryKey: expiryKey) {
                await store.update(dose, patch, preview: preview(id: dose.id))
            } else {
                nil
            }
        } else if let body = draft.createBody(expiryKey: expiryKey) {
            await store.create(body, preview: preview(id: "pending-\(UUID().uuidString)"), idempotencyKey: idempotencyKey)
        } else {
            nil
        }
        guard saved != nil else {
            saveError = store.lastError
            return false
        }
        return true
    }

    private func preview(id: String) -> Vaccination {
        draft.preview(
            of: dose,
            id: id,
            customVaccines: ownChoices,
            practitioners: practitionerChoices,
            expiryKey: expiryKey
        )
    }
}
