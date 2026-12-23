import Foundation

/// Server 1.51 (#221 point 2): a scan review row printed in another unit
/// than its marker's.
///
/// Only rows of a server read carry the marker's further units
/// (`markerUnits` on `POST /api/labs/ocr/extract`), and only those rows send
/// their printed unit on commit, so only they are read here. The server
/// converts on commit; the review only says beforehand what Save will store.
extension LabScanRow {
    enum UnitReading: Equatable {
        /// The marker takes the printed unit with the person's factor:
        /// `stored` is the value Save will store in the marker's unit.
        case converts(BiomarkerUnitFactor, stored: Double?)
        /// The marker has no factor for the printed unit yet. The server may
        /// still know the pair from its own tables; the review only offers to
        /// add the unit to the marker.
        case notTaken(String)
    }

    /// What the printed unit means for this row, or `nil` when there is
    /// nothing to say: a free-text or qualitative row, the marker's own unit,
    /// no unit, or a server that sends no `markerUnits` (before 1.51).
    var unitReading: UnitReading? {
        guard isLinked, requiresUnit, resultType == .numeric, !noUnit,
              let markerUnit, !LabUnit.isNoUnit(markerUnit),
              let markerUnits else { return nil }
        let printed = unit.trimmingCharacters(in: .whitespaces)
        guard !printed.isEmpty, !BiomarkerUnitFactor.same(printed, markerUnit) else { return nil }
        if let match = BiomarkerUnitFactor.match(printed, in: markerUnits) {
            return .converts(match, stored: LocaleDecimalParser.parse(value).map { $0 * match.factor })
        }
        return .notTaken(printed)
    }

    /// "4,500 10³/µL": the value Save will store, in the reader's locale.
    static func storedText(_ value: Double, unit: String, locale: Locale = .current) -> String {
        let number = value.formatted(.number.precision(.significantDigits(1 ... 6)).locale(locale))
        return "\(number) \(LabUnit.display(unit))"
    }
}
