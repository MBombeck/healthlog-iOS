import SwiftUI

/// The category row of both forms, and the name of a new category under it.
struct MedicationCategoryPicker: View {
    @Binding var pick: MedicationCategoryPick
    @Bindable var model: MedicationCategoriesModel

    @Environment(\.appContainer) private var container

    var body: some View {
        HLFormPicker(
            "Category",
            selection: $pick,
            options: MedicationCategoryPick.options(own: model.own, current: pick)
        ) { option in
            Text(verbatim: option.displayName)
        }
        .task { await model.load(container?.medicationsRepo) }
        .accessibilityIdentifier("med.form.category")
        if pick == .new {
            HLFormField("medications.category.name.label") {
                TextField("medications.category.name.placeholder", text: $model.newName)
                    .onChange(of: model.newName) { _, name in
                        let capped = String(name.prefix(MedicationsRepository.categoryLabelLimit))
                        if capped != name { model.newName = capped }
                    }
                    .accessibilityIdentifier("med.form.category.name")
            }
        }
    }
}
