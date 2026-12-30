import SwiftUI

/// Every marker the person keeps, searchable, for one value read off a report:
/// a row of the scan review (#362) or a fact of a document (#291). The
/// first line takes the link off again; the value then keeps the name from the
/// report. A tap chooses and goes back.
struct LabScanMarkerPicker: View {
    let markers: (String) -> [BiomarkerDTO]
    let selectedID: String?
    /// `false` where the value cannot stand without a marker.
    var allowsNone = true
    let choose: (BiomarkerDTO?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    static var noneTitle: String {
        String(localized: "labs.add.biomarker.none")
    }

    var body: some View {
        List {
            Section {
                if allowsNone {
                    HLChoiceRow(title: Text(verbatim: Self.noneTitle), detail: nil, isSelected: selectedID == nil) {
                        take(nil)
                    }
                    .accessibilityIdentifier("labs.scan.marker.none")
                }
                ForEach(markers(query)) { marker in
                    HLChoiceRow(
                        title: Text(verbatim: marker.name),
                        detail: HLRowDetail.text([LabPanelName.display(marker.panel), LabUnit.standalone(marker.unit)]),
                        isSelected: marker.id == selectedID
                    ) {
                        take(marker)
                    }
                    .accessibilityIdentifier("labs.scan.marker.row")
                }
            }
            .hlFormRowSurface()
        }
        .hlPageMargins()
        .navigationTitle(Text("labs.add.biomarker.section"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("labs.scan.marker.search"))
        .accessibilityIdentifier("labs.scan.marker.picker")
    }

    private func take(_ marker: BiomarkerDTO?) {
        choose(marker)
        dismiss()
    }
}

extension LabScanMarkerPicker {
    /// For one row of the scan review.
    init(scan: LabScanStore, row: Binding<LabScanRow>) {
        self.init(
            markers: { scan.markers(matching: $0) },
            selectedID: row.wrappedValue.biomarkerId,
            choose: { row.wrappedValue.link(to: $0) }
        )
    }
}

extension Collection<BiomarkerDTO> {
    /// The markers a person can choose by hand, found by name, other spelling
    /// or panel.
    func matching(_ query: String) -> [BiomarkerDTO] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return selectable }
        return selectable.filter { marker in
            ([marker.name] + marker.aliases + [LabPanelName.display(marker.panel)].compactMap(\.self))
                .contains { $0.localizedStandardContains(needle) }
        }
    }
}
