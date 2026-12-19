import SwiftUI

/// One dose: the vaccine, the day, the place in the series, dose number, lot
/// and (from server 1.51, when set) the batch expiry, the practice and the
/// site; then the note in full. Edit and delete (with a question) in the
/// page's menu while the record allows MANAGE on the profile section;
/// without it the page is read-only.
///
/// Pushed on its own it heads itself with the system title; beside the list
/// (``VaccinationsScreen`` on a wide window) it takes a column header and its
/// actions stand in the list's bar.
struct VaccinationDetailScreen: View {
    @Environment(\.dismiss) private var dismiss

    let store: VaccinationsStore
    let doseID: String
    let permissions: VaccinationPermissions
    var isEmbedded = false

    @State private var showEdit = false

    private var dose: Vaccination? {
        store.vaccination(id: doseID)
    }

    var body: some View {
        HLPage {
            if let dose {
                if isEmbedded {
                    HLColumnHeader(verbatim: VaccinationsPresentation.title(dose), titleIdentifier: "vaccinations.detail.title")
                }
                VaccinationDetailContent(dose: dose)
                if let error = store.lastError {
                    HLFormErrorText(error)
                }
            } else if store.isLoading || !store.hasLoaded {
                HLInlineProgress()
                    .hlStateFreeArea()
            } else {
                HLEmptyState(icon: VaccinationsPresentation.symbol, title: "vaccinations.notFound")
                    .hlStateFreeArea()
                    .accessibilityIdentifier("vaccinations.detail.notFound")
            }
        }
        .navigationTitle(Text(verbatim: isEmbedded ? "" : dose
                .map(VaccinationsPresentation.title) ?? String(localized: "vaccinations.title")))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(isEmbedded ? .none : Self.actions(dose: dose, permissions: permissions, store: store, edit: {
            showEdit = true
        }, deleted: { dismiss() }))
        .hlDeleteConfirmation()
        .accessibilityIdentifier("vaccinations.detail")
        .task(id: doseID) {
            if !store.hasLoaded { await store.load() }
        }
        .sheet(isPresented: $showEdit) {
            if let dose { VaccinationSheet(store: store, dose: dose) }
        }
    }

    /// Edit and delete in one menu; none without MANAGE.
    static func actions(
        dose: Vaccination?,
        permissions: VaccinationPermissions,
        store: VaccinationsStore,
        edit: @escaping () -> Void,
        deleted: @escaping @MainActor () -> Void
    ) -> HLTabHeaderActions {
        guard let dose, permissions.canManage else { return .none }
        return [
            .more(identifier: "vaccinations.detail.menu") {
                Button("vaccinations.editTitle", systemImage: "pencil", action: edit)
                    .accessibilityIdentifier("vaccinations.detail.edit")
                HLDeleteMenuItem(.confirmed(title: "vaccinations.deleteTitle", message: "vaccinations.deleteDescription") {
                    if await store.delete(dose) { deleted() }
                })
            }
        ]
    }
}

/// The body of the dose page, shared by the pushed page and the column.
struct VaccinationDetailContent: View {
    let dose: Vaccination

    var body: some View {
        HLCard {
            HLFactGroup {
                HLFactRow("vaccinations.form.date", value: VaccinationsPresentation.day(dose))
                if let words = VaccinationsPresentation.ownWording(dose) {
                    HLFactRow("vaccinations.form.freeTextLabel", value: words)
                }
                if let series = VaccinationsPresentation.seriesText(dose) {
                    HLFactRow("vaccinations.field.series", value: series)
                }
                if let lot = VaccinationsPresentation.trimmed(dose.lotNumber) {
                    HLFactRow("vaccinations.form.lot", value: lot)
                }
                if let expiry = VaccinationsPresentation.lotExpiry(dose) {
                    HLFactRow("vaccinations.form.lotExpiry", value: expiry)
                }
                if let person = dose.practitioner,
                   let lines = VaccinationsPresentation.practitionerLines(name: person.name, practice: person.practice)
                {
                    HLFactRow("vaccinations.form.practitioner", value: lines.title, detail: lines.detail)
                }
                if let site = dose.site {
                    HLFactRow("vaccinations.form.site", value: site.label)
                }
            }
        }
        .accessibilityIdentifier("vaccinations.detail.facts")
        if let note = VisitsPresentation.note(dose.note) {
            HLSectionHeader("vaccinations.form.note", rank: .area)
            HLCard {
                VisitNoteText(text: note)
            }
            .accessibilityIdentifier("vaccinations.detail.note")
        }
    }
}
