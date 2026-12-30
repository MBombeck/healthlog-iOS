import SwiftUI

/// One dose: the vaccine, the day, the place in the series, dose number, lot
/// and (from server 1.51, when set) the batch expiry, the practice and the
/// site and the day of a planned booster; then the note in full and the
/// documents filed against it, each opening in the vault. Edit and delete in
/// the page's menu while the record allows MANAGE on the profile section;
/// without it the page is read-only. A delete can be taken back. The page reads
/// its dose itself, so one that is not in the list yet opens as well.
///
/// Pushed on its own it heads itself with the system title; beside the list
/// (``VaccinationsScreen`` on a wide window) it takes a column header and its
/// actions stand in the list's bar.
struct VaccinationDetailScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container

    let store: VaccinationsStore
    let doseID: String
    let permissions: VaccinationPermissions
    var isEmbedded = false

    @State private var editing: Vaccination?
    /// What reading the dose on its own came to; `nil` until it answered.
    @State private var answer: RecordRefreshResult?

    private var dose: Vaccination? {
        store.vaccination(id: doseID)
    }

    var body: some View {
        HLPage {
            if let dose {
                if isEmbedded {
                    HLColumnHeader(verbatim: VaccinationsPresentation.title(dose), titleIdentifier: "vaccinations.detail.title")
                }
                VaccinationDetailContent(
                    dose: dose,
                    renewal: VaccinationBoosterOffer.renewal(for: dose, in: store.renewals, doses: store.vaccinations),
                    files: container?.moduleGate.isEnabled(.inboundDocuments) == false
                        ? [] : VaccinationsPresentation.files(store.documents[dose.id])
                )
                if let error = store.lastError {
                    HLFormErrorText(error)
                }
            } else {
                RecordUnreadState(
                    answer: answer,
                    icon: VaccinationsPresentation.symbol,
                    goneTitle: "vaccinations.notFound",
                    goneIdentifier: "vaccinations.detail.notFound",
                    retry: read
                )
            }
        }
        .navigationTitle(Text(verbatim: isEmbedded ? "" : dose
                .map(VaccinationsPresentation.title) ?? String(localized: "vaccinations.title")))
        .navigationBarTitleDisplayMode(.inline)
        .hlPageActions(isEmbedded ? .none : Self.actions(dose: dose, permissions: permissions, store: store, edit: {
            editing = dose
        }, deleted: { dismiss() }))
        .hlDeleteConfirmation()
        .accessibilityIdentifier("vaccinations.detail")
        .task(id: doseID) { await read() }
        .sheet(item: $editing) { dose in
            VaccinationSheet(store: store, dose: dose, permissions: permissions)
        }
    }

    /// The dose first, then the list when nothing has read it yet: the booster
    /// comes from there, and offline the stored list may still have the dose.
    private func read() async {
        let result = await store.refresh(id: doseID)
        if !store.hasLoaded { await store.load() }
        guard !Task.isCancelled else { return }
        answer = result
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
                HLDeleteMenuItem(.undoable {
                    if await store.delete(dose) { deleted() }
                })
            }
        ]
    }
}

/// The body of the dose page, shared by the pushed page and the column.
struct VaccinationDetailContent: View {
    let dose: Vaccination
    var renewal: VaccinationRenewal?
    var files: [ImagingLinkedFile] = []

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
                if let day = renewal.flatMap({ VaccinationsPresentation.boosterDay($0) }) {
                    HLFactRow("vaccinations.booster.next", value: day)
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
        if !files.isEmpty {
            HLSectionHeader("vaccinations.form.documents", rank: .area)
            HLCard(layout: .rows) {
                ForEach(files) { file in
                    ImagingFileRow(file: file, kind: .vaccination)
                        .hlRowLink {
                            RelatedRecordDestination(
                                link: RelatedLink(kind: .document, recordID: file.id, label: file.title, date: file.date)
                            )
                        }
                }
            }
            .accessibilityIdentifier("vaccinations.detail.documents")
        }
    }
}
