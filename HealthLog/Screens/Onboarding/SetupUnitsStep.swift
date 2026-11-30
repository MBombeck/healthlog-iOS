import SwiftUI

/// Region and units: the display name, the time zone of this device and the
/// units, on one screen. Every field arrives filled, so "Continue" confirms
/// them. The glucose unit is asked only when glucose is one of the areas.
struct SetupUnitsStep: View {
    /// What the screen sends on "Continue".
    struct Answer: Equatable {
        var displayName: String
        var unitPreference: HLUnitPreference
        /// `nil` when glucose is not one of the areas.
        var glucoseUnit: GlucoseUnit?
        var timezone: String
    }

    let needs: SetupLedger.Needs
    let displayName: String
    let isWorking: Bool
    let onContinue: (Answer) -> Void
    let onSkip: () -> Void

    @State private var name = ""
    @State private var unitPreference = HLUnitPreference.metric
    @State private var glucoseUnit = GlucoseUnit.mgdL
    @State private var seeded = false

    private var asksGlucose: Bool {
        Self.asksGlucose(areas: needs.areas)
    }

    private var timezone: String {
        TimeZone.current.identifier
    }

    var body: some View {
        SetupStepScaffold(
            symbol: "globe",
            title: "setup.units.title",
            message: "setup.units.body",
            isWorking: isWorking,
            onContinue: {
                onContinue(Answer(
                    displayName: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    unitPreference: unitPreference,
                    glucoseUnit: asksGlucose ? glucoseUnit : nil,
                    timezone: timezone
                ))
            },
            onSkip: onSkip,
            content: {
                HLCard {
                    VStack(alignment: .leading, spacing: HLLayout.rowSpacing) {
                        HLTextField(title: String(localized: "Display name"), text: $name, kind: .text)
                            .accessibilityIdentifier("setup.units.name")
                        HLAdaptiveSegmentedPicker(
                            "setup.units.system",
                            selection: $unitPreference,
                            labels: ["setup.units.metric", "setup.units.imperial"]
                        ) {
                            Text("setup.units.metric").tag(HLUnitPreference.metric)
                            Text("setup.units.imperial").tag(HLUnitPreference.imperial)
                        }
                        .accessibilityIdentifier("setup.units.system")
                        if asksGlucose {
                            HLAdaptiveSegmentedPicker(
                                "setup.units.glucose",
                                selection: $glucoseUnit,
                                labels: ["setup.units.glucose.mgdl", "setup.units.glucose.mmol"]
                            ) {
                                Text("setup.units.glucose.mgdl").tag(GlucoseUnit.mgdL)
                                Text("setup.units.glucose.mmol").tag(GlucoseUnit.mmolL)
                            }
                            .accessibilityIdentifier("setup.units.glucose")
                        }
                    }
                }
                HLCard(footer: "setup.units.timezone.hint", layout: .rows) {
                    HLRow("setup.units.timezone", value: Text(verbatim: timezone))
                }
            }
        )
        .onAppear {
            guard !seeded else { return }
            seeded = true
            name = displayName
            unitPreference = Self.unitPreference(answered: needs.units.unitPreference, locale: .current)
            if needs.units.glucoseUnit == GlucoseUnit.mmolL.serverValue { glucoseUnit = .mmolL }
        }
    }

    static func asksGlucose(areas: [String]) -> Bool {
        areas.contains("glucose")
    }

    /// The answer given before, else what the device's region measures in.
    static func unitPreference(answered: String?, locale: Locale) -> HLUnitPreference {
        if let answered, let known = HLUnitPreference(rawValue: answered) { return known }
        return locale.measurementSystem == .metric ? .metric : .imperial
    }
}
