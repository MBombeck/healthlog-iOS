import SwiftUI

/// Every marker the person keeps, searchable, for one row of the scan review
/// (#362). The first line takes the link off again; the row then keeps the
/// name from the report. A tap chooses and goes back.
struct LabScanMarkerPicker: View {
    let scan: LabScanStore
    @Binding var row: LabScanRow

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    static var noneTitle: String {
        String(localized: "labs.add.biomarker.none")
    }

    var body: some View {
        List {
            Section {
                HLChoiceRow(title: Text(verbatim: Self.noneTitle), detail: nil, isSelected: !row.isLinked) {
                    choose(nil)
                }
                .accessibilityIdentifier("labs.scan.marker.none")
                ForEach(scan.markers(matching: query)) { marker in
                    HLChoiceRow(
                        title: Text(verbatim: marker.name),
                        detail: HLRowDetail.text([LabPanelName.display(marker.panel), LabUnit.standalone(marker.unit)]),
                        isSelected: marker.id == row.biomarkerId
                    ) {
                        choose(marker)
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

    private func choose(_ marker: BiomarkerDTO?) {
        row.link(to: marker)
        dismiss()
    }
}
