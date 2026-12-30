import SwiftUI

/// The symptoms to log as chips, as on the web's quick entry: each chip
/// toggles, so several that came together are picked in one go (#45).
///
/// From ``filterThreshold`` + 1 symptoms on (the server admits 30 of one's
/// own since 1.48.4, plus the built-in ones Apple Health created) a filter
/// field stands above the chips; the picked chips stay while the filter
/// hides the others, so a choice never disappears. The last chip adds an own
/// symptom (#285).
struct SymptomChipPicker: View {
    let definitions: [SymptomDefinition]
    let picked: [String]
    let onToggle: (String) -> Void
    /// Opens the sheet for an own symptom; `nil` where the person may only
    /// pick (a shared record without the right to change its list).
    var onAdd: (() -> Void)?
    @State private var filter = ""

    /// The web's `SYMPTOM_FILTER_THRESHOLD`: up to this many chips fit a
    /// glance on a phone.
    nonisolated static let filterThreshold = 12

    nonisolated static func showsFilter(count: Int) -> Bool {
        count > filterThreshold
    }

    /// The chips a filter leaves: every one whose name holds the text, and
    /// the picked ones (the web's `filterSymptomChips`).
    nonisolated static func filtered(
        _ definitions: [SymptomDefinition],
        filter: String,
        picked: [String]
    ) -> [SymptomDefinition] {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return definitions }
        return definitions.filter { definition in
            picked.contains(definition.id)
                || (definition.label ?? "").localizedStandardContains(needle)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            HLRowTitle("symptoms.field.symptom")
            if Self.showsFilter(count: definitions.count) {
                TextField("symptoms.filter.placeholder", text: $filter)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("symptoms.edit.filter")
            }
            let shown = Self.filtered(definitions, filter: filter, picked: picked)
            if shown.isEmpty {
                HLEmptyNote("symptoms.filter.empty")
            }
            if !shown.isEmpty || onAdd != nil {
                HLFlowLayout {
                    ForEach(shown) { definition in
                        HLChip(
                            verbatim: SymptomEventFormat.label(definition.label),
                            isSelected: picked.contains(definition.id)
                        ) {
                            onToggle(definition.id)
                        }
                        .accessibilityIdentifier("symptoms.chip.\(definition.id)")
                    }
                    if let onAdd {
                        HLChip("symptoms.manage.own", systemImage: "plus", isSelected: false, action: onAdd)
                            .accessibilityIdentifier("symptoms.chip.add")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("symptoms.edit.symptom")
    }
}
