import SwiftUI

/// Log or edit a vaccination: one form with two titles, as on the web
/// (`vaccination-sheet.tsx`). The vaccine (a catalogue pick, an own vaccine
/// or the record's own words) and the day lead; dose, lot, practice and note
/// follow, then the documents filed against it and, for a vaccine with a usual
/// interval and no booster planned yet, the reminder for it. The rarer
/// fields, the series length, the injection site and the own vaccines, wait
/// under the centred "Advanced" link. The batch expiry appears beside the lot
/// only when the server takes it (``VaccinationLotExpiry``).
///
/// Saving is optimistic (``VaccinationsStore``): the list shows the dose at
/// once. A refusal takes it back and the sheet stays open with the reason
/// and everything typed. A new dose keeps its idempotency key for the life
/// of the sheet, so a retry after a lost answer records it once.
struct VaccinationSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appContainer) private var container

    let store: VaccinationsStore
    /// `nil` logs a new dose.
    let dose: Vaccination?
    let permissions: VaccinationPermissions

    @State private var draft: VaccinationDraft
    @State private var initial: VaccinationDraft
    @State private var filing = RecordFiling<VaccinationCreate, Vaccination>()
    @State private var saveError: String?
    @State private var showAdvanced: Bool
    /// The booster reminder to plan with the dose, in months.
    @State private var boosterMonths: Int?
    /// The documents filed so far; `nil` until an edit has read them, and
    /// then the form neither shows nor touches them.
    @State private var filed: [String]?
    /// Names of files picked or uploaded in this sheet, by id.
    @State private var added: [String: ImagingLinkedFile] = [:]
    @State private var showUpload = false
    /// The files this sheet put into the vault itself.
    @State private var uploads = ImagingSheetUploads()
    /// Read once when the sheet opens, so a dose saved meanwhile does not
    /// move the field.
    @State private var expiryKey: String?

    init(store: VaccinationsStore, dose: Vaccination?, permissions: VaccinationPermissions) {
        self.store = store
        self.dose = dose
        self.permissions = permissions
        _filed = State(initialValue: dose == nil ? [] : nil)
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
            isDirty: draft != initial || boosterMonths != nil || !uploads.isEmpty,
            onClose: discardUploads
        ) {
            Form {
                vaccineSection
                doseSection
                noteSection
                if let offer {
                    VaccinationBoosterSection(offer: offer, months: $boosterMonths)
                }
                if showsDocuments {
                    VaccinationDocumentsSection(
                        files: linkedFiles,
                        selected: draft.documentIds,
                        permissions: permissions,
                        unlink: { draft.unlink($0) },
                        toggle: { toggle($0, isOn: $1) },
                        upload: { showUpload = true }
                    )
                }
                advancedSection
                if let saveError {
                    Section { HLFormErrorText(saveError) }
                        .hlFormRowSurface()
                }
            }
            .hlPageMargins()
            .accessibilityIdentifier("vaccinations.sheet")
            .sheet(isPresented: $showUpload) { uploadSheet }
        }
        .task { await loadChoices() }
        .task { await loadDocuments() }
        // Another vaccine has another interval, or none.
        .onChange(of: draft.choice) { boosterMonths = nil }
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
            PractitionerPickerRow(
                title: "vaccinations.form.practitioner",
                selection: $draft.practitionerId,
                current: ownPractitioner
            )
        }
        .hlFormRowSurface()
    }

    private var noteSection: some View {
        Section {
            HLFormField("vaccinations.form.note") {
                TextField(text: capped(\.note, VaccinationLimit.note), prompt: Text("Optional"), axis: .vertical) {
                    Text("vaccinations.form.note")
                }
                .lineLimit(2 ... 8)
                .accessibilityIdentifier("vaccinations.field.note")
            }
        }
        .hlFormRowSurface()
    }

    /// The series length, the site and the own vaccines wait behind the centred "Advanced"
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
                if permissions.canAdd {
                    HLSettingsActionRow(title: "vaccinations.custom.title", presents: .push) {
                        CustomVaccinesScreen(store: store, permissions: permissions)
                    }
                    .accessibilityIdentifier("vaccinations.custom.open")
                }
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
        var list = store.customVaccines
        if let own = dose?.customVaccine, !list.contains(where: { $0.id == own.id }) {
            list.append(own)
        }
        return list
    }

    /// The practice the dose names, also when it is no longer in the
    /// address book.
    private var ownPractitioner: SeriesPractitioner? {
        dose?.practitioner.flatMap { own in
            SeriesPractitioner(id: own.id, name: own.name, specialty: own.specialty, practice: own.practice)
        }
    }

    /// The address book as the form's preview names a practice.
    private var practitionerChoices: [SeriesPractitioner] {
        container?.practitionersStore.entries.map(\.reference) ?? []
    }

    /// Read when the sheet opens; a server without own vaccines, or a failed
    /// read, leaves the picker to what the dose already names.
    private func loadChoices() async {
        await store.loadCustomVaccines()
    }

    private func capped(_ path: WritableKeyPath<VaccinationDraft, String>, _ limit: Int) -> Binding<String> {
        Binding(
            get: { draft[keyPath: path] },
            set: { draft[keyPath: path] = VaccinationDraft.capped($0, at: limit) }
        )
    }
}

// MARK: - Booster and documents

private extension VaccinationSheet {
    /// The reminder the picked vaccine can carry, `nil` when there is none.
    var offer: VaccinationBoosterOffer? {
        guard permissions.canPlanBooster else { return nil }
        return VaccinationBoosterOffer.resolve(
            slug: draft.slug,
            custom: draft.customId.flatMap { id in ownChoices.first { $0.id == id } },
            renewals: store.renewals
        )
    }

    var showsDocuments: Bool {
        guard filed != nil, container?.moduleGate.isEnabled(.inboundDocuments) != false else { return false }
        return permissions.canPickDocuments || permissions.canUploadDocuments || !linkedFiles.isEmpty
    }

    /// The filed documents the sheet can name, in link order. Hidden ones
    /// stay filed.
    var linkedFiles: [ImagingLinkedFile] {
        let own = Dictionary(
            VaccinationsPresentation.files(dose.flatMap { store.documents[$0.id] }).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return draft.documentIds.compactMap { own[$0] ?? added[$0] }
    }

    func toggle(_ file: ImagingLinkedFile, isOn: Bool) {
        if isOn {
            added[file.id] = file
            draft.link(file.id)
        } else {
            draft.unlink(file.id)
        }
    }

    /// The list leaves a dose's documents out, so an edit reads them first.
    func loadDocuments() async {
        guard let dose, filed == nil else { return }
        await store.refresh(id: dose.id)
        guard let ids = store.documents[dose.id]?.map(\.id) else { return }
        draft.adoptDocuments(ids)
        initial.adoptDocuments(ids)
        filed = ids
    }

    @ViewBuilder
    var uploadSheet: some View {
        if let documents = container?.documentsStore {
            DocumentUploadSheet(
                store: documents,
                preselectedEpisodeId: nil,
                preset: .vaccination(day: draft.dayKey()),
                onStored: { file in
                    uploads.note(file)
                    if added[file.id] == nil {
                        added[file.id] = ImagingLinkedFile(id: file.id, label: nil, date: draft.dayKey())
                    }
                    draft.link(file.id)
                }
            )
        }
    }

    /// Trashes the files uploaded here that the dose does not keep, as the
    /// imaging sheet does. Runs past the sheet's close.
    func cleanUp(keeping linked: [String]) {
        let ids = uploads.leftBehind(keeping: linked)
        guard !ids.isEmpty, let repository = container?.documentsRepo else { return }
        let documents = container?.documentsStore
        Task {
            await ImagingSheetUploads.trash(ids, using: repository)
            await documents?.load()
        }
    }

    /// The sheet is thrown away: every file uploaded here goes.
    func discardUploads() {
        cleanUp(keeping: [])
    }

    // MARK: - Save

    /// `true` when the dose went out and the sheet may close.
    func save() async -> Bool {
        saveError = nil
        let saved: Vaccination? = if let dose {
            await change(dose)
        } else if let body = draft.createBody(expiryKey: expiryKey) {
            await filing.save(body) {
                await store.create($0, preview: preview(id: "pending-\(UUID().uuidString)"), attempt: $1)
            } amend: {
                await change($0)
            }
        } else {
            nil
        }
        guard let saved else {
            saveError = store.lastError
            return false
        }
        cleanUp(keeping: draft.documentIds)
        if offer != nil, let boosterMonths {
            // The dose is saved either way; a failure shows on the list.
            await store.planBooster(for: saved, VaccinationBoosterPlan(
                intervalMonths: boosterMonths,
                label: VaccinationsPresentation.boosterLabel(saved)
            ))
        }
        return true
    }

    /// Sends what the form changed on a dose the server has.
    private func change(_ dose: Vaccination) async -> Vaccination? {
        guard let patch = draft.patch(for: dose, expiryKey: expiryKey, documents: filed) else { return nil }
        return await store.update(dose, patch, preview: preview(id: dose.id))
    }

    func preview(id: String) -> Vaccination {
        draft.preview(
            of: dose,
            id: id,
            customVaccines: ownChoices,
            practitioners: practitionerChoices,
            expiryKey: expiryKey
        )
    }
}
