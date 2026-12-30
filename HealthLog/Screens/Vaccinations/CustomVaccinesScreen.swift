import SwiftUI

/// The record's own vaccines (server 1.42): products the catalogue does not
/// list. Reached from the vaccination form's "Advanced" fold, laid out like
/// the seizure types. A tap edits, a swipe removes after a question; a removed
/// vaccine leaves its name on the doses that carried it. Adding needs WRITE on
/// the profile section, changing and removing MANAGE.
struct CustomVaccinesScreen: View {
    let store: VaccinationsStore
    let permissions: VaccinationPermissions

    @State private var editing: CustomVaccineEditTarget?
    @State private var error: String?

    var body: some View {
        List {
            if store.customVaccines.isEmpty {
                Section {
                    HLEmptyState(
                        icon: VaccinationsPresentation.symbol,
                        title: "vaccinations.custom.empty",
                        message: "vaccinations.custom.description"
                    ) {
                        if permissions.canAdd {
                            HLButton("vaccinations.custom.add", systemImage: "plus", variant: .secondary) { editing = .new }
                                .accessibilityIdentifier("vaccinations.custom.empty.add")
                        }
                    }
                    .hlFreeAreaListRow()
                }
            } else {
                Section {
                    ForEach(store.customVaccines) { vaccine in row(vaccine) }
                } footer: {
                    Text("vaccinations.custom.description")
                }
                .hlFormRowSurface()
            }
            if let error, !error.isEmpty {
                Section { HLFormErrorText(error) }
                    .hlFormRowSurface()
            }
        }
        .scrollContentBackground(.hidden)
        .background(HLSurface.primary)
        .hlPageMargins()
        .navigationTitle(Text("vaccinations.custom.title"))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(actions)
        .hlDeleteConfirmation()
        .accessibilityIdentifier("vaccinations.custom")
        .task { await store.loadCustomVaccines() }
        .sheet(item: $editing) { target in
            CustomVaccineSheet(store: store, vaccine: target.vaccine)
        }
    }

    private var actions: HLTabHeaderActions {
        guard permissions.canAdd, !store.customVaccines.isEmpty else { return .none }
        return [.add(label: "vaccinations.custom.add", identifier: "vaccinations.custom.add") { editing = .new }]
    }

    @ViewBuilder
    private func row(_ vaccine: Vaccination.CustomVaccineRef) -> some View {
        let label = HLRow(
            title: Text(verbatim: vaccine.name),
            detail: VaccinationsPresentation.protects(vaccine).map { Text(verbatim: $0) },
            accessory: permissions.canManage ? .chevron : .none
        ) {
            HLRowGlyph(symbol: VaccinationsPresentation.symbol)
        }
        if permissions.canManage {
            HLRowButton { editing = .edit(vaccine) } label: { label }
                .accessibilityIdentifier("vaccinations.custom.row")
                .hlRowActions(
                    delete: .confirmed(title: "vaccinations.custom.deleteTitle", message: "vaccinations.custom.deleteConfirm") {
                        error = await store.deleteCustomVaccine(vaccine)
                    },
                    edit: HLRowEdit { editing = .edit(vaccine) }
                )
        } else {
            label
        }
    }
}

/// Which own vaccine the sheet edits.
enum CustomVaccineEditTarget: Identifiable {
    case new
    case edit(Vaccination.CustomVaccineRef)

    var id: String {
        switch self {
        case .new: "new"
        case let .edit(vaccine): vaccine.id
        }
    }

    var vaccine: Vaccination.CustomVaccineRef? {
        if case let .edit(vaccine) = self { return vaccine }
        return nil
    }
}

/// Add or change one own vaccine: its name and the diseases it protects
/// against are required; the series length and the booster interval are not.
struct CustomVaccineSheet: View {
    let store: VaccinationsStore
    let vaccine: Vaccination.CustomVaccineRef?

    @State private var name: String
    @State private var components: Set<String>
    @State private var seriesDoses: Int?
    @State private var boosterMonths: Int?
    @State private var filing = RecordFiling<CustomVaccineWrite, Vaccination.CustomVaccineRef>()
    @State private var saveError: String?
    /// The diseases, those already chosen first; fixed when the sheet opens,
    /// so a row never moves under the finger.
    private let diseases: [(slug: String, name: String)]

    init(store: VaccinationsStore, vaccine: Vaccination.CustomVaccineRef?) {
        self.store = store
        self.vaccine = vaccine
        let chosen = Set(vaccine?.components ?? [])
        _name = State(initialValue: vaccine?.name ?? "")
        _components = State(initialValue: chosen)
        _seriesDoses = State(initialValue: vaccine?.typicalSeriesDoses)
        _boosterMonths = State(initialValue: vaccine?.boosterIntervalMonths)
        let all = VaccineCatalog.antigensByName()
        diseases = all.filter { chosen.contains($0.slug) } + all.filter { !chosen.contains($0.slug) }
    }

    private var write: CustomVaccineWrite? {
        CustomVaccineWrite(
            name: name,
            components: components,
            typicalSeriesDoses: seriesDoses,
            boosterIntervalMonths: boosterMonths
        )
    }

    private var isDirty: Bool {
        name != (vaccine?.name ?? "") || components != Set(vaccine?.components ?? [])
            || seriesDoses != vaccine?.typicalSeriesDoses || boosterMonths != vaccine?.boosterIntervalMonths
    }

    var body: some View {
        HLSheetScaffold(
            vaccine == nil ? "vaccinations.custom.add" : "vaccinations.custom.editTitle",
            action: vaccine == nil
                ? .add(isEnabled: write != nil) { await save() }
                : .save(isEnabled: write != nil) { await save() },
            isDirty: isDirty
        ) {
            Form {
                Group {
                    Section {
                        HLFormField("vaccinations.custom.name") {
                            TextField(text: $name.hlCapped(at: CustomVaccineWrite.nameLimit), prompt: Text(verbatim: "")) {
                                Text("vaccinations.custom.name")
                            }
                            .accessibilityIdentifier("vaccinations.custom.field.name")
                        }
                        HLFormPicker(
                            "vaccinations.form.seriesDoses",
                            selection: $seriesDoses,
                            options: [nil] + VaccinationLimit.seriesDoses.map(Optional.some)
                        ) { count in
                            count.map { Text($0, format: .number) } ?? Text("vaccinations.form.siteNone")
                        }
                        HLFormPicker(
                            "vaccinations.custom.booster",
                            selection: $boosterMonths,
                            options: [nil] + VaccinationBoosterOffer.monthChoices(including: vaccine?.boosterIntervalMonths ?? 12)
                                .map(Optional.some)
                        ) { months in
                            months.map { Text(verbatim: VaccinationsPresentation.interval(months: $0)) }
                                ?? Text("vaccinations.form.siteNone")
                        }
                    }
                    Section {
                        ForEach(diseases, id: \.slug) { disease in
                            let isOn = components.contains(disease.slug)
                            HLChoiceRow(title: Text(verbatim: disease.name), isSelected: isOn, mode: .multiple) {
                                if isOn { components.remove(disease.slug) } else { components.insert(disease.slug) }
                            }
                        }
                    } header: {
                        HLSectionHeader("vaccinations.custom.components")
                    } footer: {
                        Text("vaccinations.custom.componentsHint")
                    }
                    if let saveError, !saveError.isEmpty {
                        Section { HLFormErrorText(saveError) }
                    }
                }
                .hlFormRowSurface()
            }
            .hlPageMargins()
            .accessibilityIdentifier("vaccinations.custom.sheet")
        }
    }

    private func save() async -> Bool {
        guard let write else { return false }
        saveError = await store.saveCustomVaccine(id: vaccine?.id, write, filing: filing)
        return saveError == nil
    }
}

private extension Binding<String> {
    /// Caps the text at the server's bound while typing.
    func hlCapped(at limit: Int) -> Binding<String> {
        Binding(get: { wrappedValue }, set: { wrappedValue = VaccinationDraft.capped($0, at: limit) })
    }
}
