import Foundation

/// Picker-friendly enumeration of `MedicationTreatmentClass` server values.
enum MedicationTreatmentClassOption: String, CaseIterable, Identifiable {
    case generic = "GENERIC"
    case glp1 = "GLP1"

    var id: String {
        rawValue
    }

    var wireValue: String {
        rawValue
    }

    var displayName: String {
        switch self {
        case .generic: String(localized: "med.treatmentClass.generic")
        case .glp1: "GLP-1" // drug-class name, identical in every locale
        }
    }

    /// **The class as it may stand next to a medication's name** (detail
    /// badge, doctor report), from the server's raw `treatmentClass`.
    ///
    /// `GENERIC` is the default every ordinary medication carries. It says
    /// nothing about the medication, the web shows no word for it, and the
    /// raw value used to reach the screen as a "GENERIC" badge. So only a
    /// class that tells the reader something has a name here; the default,
    /// a missing value and a value this build does not know all read `nil`
    /// and the caller shows nothing. Never the raw value.
    static func visibleName(forWireValue raw: String?) -> String? {
        guard let raw, let option = Self(rawValue: raw.uppercased()) else { return nil }
        switch option {
        case .generic: return nil
        case .glp1: return option.displayName
        }
    }
}
