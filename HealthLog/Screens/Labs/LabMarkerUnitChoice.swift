import SwiftUI

/// Server 1.51 (#221) — the marker's further units under the printed-unit
/// field of a linked reading. A chip fills the field; the reading is then sent
/// in that unit and the server stores it converted by the person's factor,
/// shown below as "1 mil/mm3 = 1,000 10^3/µL". Nothing against a server that
/// sends no `units`, so the form stays as it was there.
struct LabMarkerUnitChoice: View {
    let marker: BiomarkerDTO
    @Binding var printedUnit: String

    var body: some View {
        let offered = BiomarkerUnitFactor.offered(for: marker)
        if !offered.isEmpty {
            HLFlowLayout {
                ForEach(offered, id: \.self) { entry in
                    HLChip(verbatim: LabUnit.display(entry.unit), isSelected: BiomarkerUnitFactor.same(printedUnit, entry.unit)) {
                        printedUnit = entry.unit
                    }
                    .accessibilityIdentifier("labs.add.markerUnit")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("labs.units.title"))
            if let chosen = BiomarkerUnitFactor.match(printedUnit, in: offered) {
                Text(verbatim: chosen.line(markerUnit: marker.unit))
                    .hlText(.note)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
