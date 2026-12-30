import Foundation

/// **The counted units a stored dose may end in** (server
/// `src/lib/medications/dose-units.ts`).
///
/// The web's dose step stores `Medication.dose` as "{amount} {unit}" with the
/// unit's raw word: "2 tablets", also for a German account. The strength units
/// (mg, ml, g) read the same in every language and are not listed.
///
/// `sachets` and `pumps` are announced for server 1.51 (#362, server
/// answer of 23 Dec 2026) and stand here, in one place, until the server's
/// contract names them. The app offers no unit to pick, so neither word shows
/// anywhere before a server has stored it.
enum MedicationDoseUnit: String, CaseIterable {
    case tablets
    case capsules
    case drops
    case puffs
    case sprays
    case pieces
    case sachets
    case pumps

    /// The unit in the language of `bundle`, for one or for several.
    func label(isOne: Bool, bundle: Bundle = .main) -> String {
        String(localized: isOne ? words.one : words.other, bundle: bundle)
    }

    private var words: (one: String.LocalizationValue, other: String.LocalizationValue) {
        switch self {
        case .tablets: ("medications.dose.unit.tablets.one", "medications.dose.unit.tablets.other")
        case .capsules: ("medications.dose.unit.capsules.one", "medications.dose.unit.capsules.other")
        case .drops: ("medications.dose.unit.drops.one", "medications.dose.unit.drops.other")
        case .puffs: ("medications.dose.unit.puffs.one", "medications.dose.unit.puffs.other")
        case .sprays: ("medications.dose.unit.sprays.one", "medications.dose.unit.sprays.other")
        case .pieces: ("medications.dose.unit.pieces.one", "medications.dose.unit.pieces.other")
        case .sachets: ("medications.dose.unit.sachets.one", "medications.dose.unit.sachets.other")
        case .pumps: ("medications.dose.unit.pumps.one", "medications.dose.unit.pumps.other")
        }
    }
}

/// **A stored dose as it is read, never as it is written.**
///
/// Only a dose of exactly one amount and one known unit is worded; everything
/// else, the person's own words included, stays as stored. The editor keeps
/// showing and sending the stored text, so a unit this build does not know
/// survives every edit unchanged.
enum MedicationDoseText {
    /// `bundle` gives the unit's language, `locale` the decimal separator. A page
    /// in another language than the app's hands both over, as
    /// ``DoctorReportStrings/dose(_:_:)`` does for the doctor's report.
    static func shown(_ stored: String, locale: Locale = .current, bundle: Bundle = .main) -> String {
        guard let (amount, unit) = split(stored) else { return stored }
        // Half a tablet reads as one: "0,5 Tablette".
        let label = unit.label(isOne: amount.value <= 1, bundle: bundle)
        let separator = locale.decimalSeparator ?? "."
        let digits = amount.text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: ".", with: separator)
        return "\(digits)\u{00A0}\(label)"
    }

    /// The amount and the known unit of a stored dose, `nil` for any other text.
    static func split(_ stored: String) -> (amount: (text: String, value: Double), unit: MedicationDoseUnit)? {
        let parts = stored.split(whereSeparator: \.isWhitespace)
        guard parts.count == 2, let unit = MedicationDoseUnit(rawValue: parts[1].lowercased()) else { return nil }
        let text = String(parts[0])
        guard text.wholeMatch(of: /\d+(?:[.,]\d+)?/) != nil,
              let value = Double(text.replacingOccurrences(of: ",", with: ".")) else { return nil }
        return ((text, value), unit)
    }
}

extension Medication {
    /// ``dose`` in the reader's language; see ``MedicationDoseText``.
    var shownDose: String {
        MedicationDoseText.shown(dose)
    }
}
