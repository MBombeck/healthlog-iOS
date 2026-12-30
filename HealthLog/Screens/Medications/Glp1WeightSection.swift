import SwiftUI

/// **The weight under the current GLP-1 dose, as the server compares it**
/// (#283; the web's note under the same curve).
///
/// Two facts and no sentence: how the weight changed over the server's window,
/// and since when the dose has been the same. No word about what it means; that
/// belongs to the talk with the practice. Absent whenever the server has no
/// comparison, or cannot say which of two medications it is about.
struct Glp1WeightSection: View {
    let medication: Medication
    /// Read by the page with its other GLP-1 data.
    let answer: Glp1Plateau.Answer?

    @Environment(MedicationsStore.self) private var medicationsStore
    @Environment(\.unitPreferences) private var units

    var body: some View {
        if let answer, let plateau = answer.plateau,
           plateau.belongs(to: medication, among: medicationsStore.medications)
        {
            HLSectionHeader("med.glp1Weight.title", rank: .area)
            HLCard {
                HLFactGroup {
                    HLFactRow(
                        label: Text("med.glp1Weight.window \(answer.windowDays)"),
                        value: Text(verbatim: Self.change(plateau.weightDeltaKg, units: units)),
                        detail: Text("med.glp1Weight.readings \(plateau.readingsCount)")
                    )
                    if let since = Self.since(plateau.doseSince) {
                        HLFactRow(
                            label: Text("med.glp1Weight.doseSince \(Self.dose(plateau))"),
                            value: Text(verbatim: since)
                        )
                    }
                }
            }
            .accessibilityIdentifier("med.glp1Weight")
        }
    }

    static func change(_ kilograms: Double, units: UnitPreferences) -> String {
        HLValueFormat.delta(
            units.displayDelta(kilograms, kind: .weight),
            unit: HLUnit(symbol: units.unitLabel(for: .weight)),
            fractionDigits: 1 ... 1
        )
    }

    static func dose(_ plateau: Glp1Plateau) -> String {
        "\(HLValueFormat.number(plateau.doseValue, fractionDigits: 0 ... 3))\u{00A0}\(plateau.doseUnit)"
    }

    /// The server's calendar day, read and printed in the zone it is anchored in.
    static func since(_ day: String) -> String? {
        let style = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        guard let date = try? Date(day, strategy: style) else { return nil }
        return MedicationCourseFormat.day(date)
    }
}
