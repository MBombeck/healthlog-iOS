import SwiftUI

/// The booster reminder in the vaccination form: off until the person turns
/// it on, then the interval, starting at the vaccine's usual one.
struct VaccinationBoosterSection: View {
    let offer: VaccinationBoosterOffer
    /// The chosen interval in months; `nil` plans nothing.
    @Binding var months: Int?

    var body: some View {
        Section {
            HLSettingsToggleRow(
                title: "vaccinations.booster.remind",
                description: nil,
                isOn: Binding(get: { months != nil }, set: { months = $0 ? offer.months : nil }),
                accessibilityID: "vaccinations.field.booster"
            )
            if let chosen = months {
                HLFormPicker(
                    "vaccinations.booster.interval",
                    selection: Binding(get: { chosen }, set: { months = $0 }),
                    options: VaccinationBoosterOffer.monthChoices(including: offer.months)
                ) { Text(verbatim: VaccinationsPresentation.interval(months: $0)) }
                    .accessibilityIdentifier("vaccinations.field.boosterInterval")
            }
        } footer: {
            if months != nil {
                Text("vaccinations.booster.hint")
            }
        }
        .hlFormRowSurface()
    }
}

/// The documents filed against a dose, the block of the imaging exam's sheet:
/// a swipe takes one off, the rows below pick from the vault or upload.
struct VaccinationDocumentsSection: View {
    let files: [ImagingLinkedFile]
    let selected: [String]
    let permissions: VaccinationPermissions
    let unlink: (String) -> Void
    let toggle: (ImagingLinkedFile, Bool) -> Void
    let upload: () -> Void

    var body: some View {
        Section {
            ForEach(files) { file in
                ImagingFileRow(file: file, kind: .vaccination)
                    .hlSwipeDelete(.undoable { unlink(file.id) })
            }
            if permissions.canPickDocuments {
                HLSettingsActionRow(title: "imaging.form.pick", presents: .push) {
                    ImagingDocumentPickerScreen(selected: selected, preferred: .vaccination, onToggle: toggle)
                }
                .accessibilityIdentifier("vaccinations.documents.pick")
            }
            if permissions.canUploadDocuments {
                HLSettingsActionRow(title: "imaging.form.upload", presents: .sheet, action: upload)
                    .accessibilityIdentifier("vaccinations.documents.upload")
            }
        } header: {
            HLSectionHeader("vaccinations.form.documents")
        }
        .hlFormRowSurface()
    }
}
