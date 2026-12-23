import Foundation

/// Server 1.51 (#221) — a further unit a marker takes readings in.
///
/// One ``unit`` is ``factor`` of the marker's own unit. A reading sent in it
/// (`POST /api/labs` with that `unit`) is stored converted into the marker's
/// unit by the server, which keeps what was sent as `sourceValue` /
/// `sourceUnit`. The app never converts a value itself; it only offers the
/// unit and shows the factor the person set.
///
/// The whole set travels on `PUT /api/biomarkers/{id}` as `units`, like the
/// aliases: what the list names stays or is added, the rest is removed.
public struct BiomarkerUnitFactor: Codable, Sendable, Equatable, Hashable {
    public let unit: String
    public let factor: Double

    public init(unit: String, factor: Double) {
        self.unit = unit
        self.factor = factor
    }
}

extension BiomarkerUnitFactor {
    /// Most units a marker takes beside its own (server `MARKER_UNIT_LIMIT`).
    static let limit = 10
    /// Longest unit the server stores.
    static let maxUnitLength = 32
    /// Largest factor the server takes.
    static let maxFactor = 1e12

    /// Whether the marker's further units can be edited: only against a server
    /// that sends them (1.51, `units` present) and only for a marker with a
    /// unit of its own for a factor to point into.
    static func editable(on marker: BiomarkerDTO?) -> Bool {
        guard let marker, marker.units != nil else { return false }
        return !LabUnit.isNoUnit(marker.unit)
    }

    /// The units a reading of `marker` can be entered in beside its own;
    /// empty against an older server.
    static func offered(for marker: BiomarkerDTO?) -> [BiomarkerUnitFactor] {
        guard let marker, !LabUnit.isNoUnit(marker.unit) else { return [] }
        return marker.units ?? []
    }

    /// A typed factor the server takes: finite, above zero, at most 10^12.
    static func parseFactor(_ text: String) -> Double? {
        guard let value = LocaleDecimalParser.parse(text), value.isFinite, value > 0, value <= maxFactor else {
            return nil
        }
        return value
    }

    /// A typed unit as it is sent, or `nil` when it is empty or too long.
    static func cleanUnit(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxUnitLength else { return nil }
        return trimmed
    }

    /// Two spellings of one unit, case and spaces aside. The server compares
    /// more forgivingly and has the last word (`biomarkers.units.duplicate`).
    static func same(_ lhs: String, _ rhs: String) -> Bool {
        let fold: (String) -> String = { $0.filter { !$0.isWhitespace }.lowercased() }
        return fold(lhs) == fold(rhs)
    }

    /// Why `unit` cannot join `units` on a marker in `markerUnit`, as the
    /// sentence the editor shows, or `nil` when it can.
    static func clash(_ unit: String, markerUnit: String, units: [BiomarkerUnitFactor]) -> String? {
        let shown = LabUnit.display(unit)
        if same(unit, markerUnit) { return String(localized: "labs.units.sameAsMarker \(shown)") }
        if units.contains(where: { same($0.unit, unit) }) { return String(localized: "labs.units.duplicate \(shown)") }
        return nil
    }

    /// The entry of `units` a printed unit names, if any.
    static func match(_ printed: String, in units: [BiomarkerUnitFactor]) -> BiomarkerUnitFactor? {
        let trimmed = printed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return units.first { same($0.unit, trimmed) }
    }

    /// The set to save when the editor opened on `original` and now holds
    /// `edited`, applied onto `fresh`, the set the server holds right before
    /// the save (the web's rule since 1.51, HealthLog 2bb2e80e5): a unit
    /// added elsewhere meanwhile (another device, a scan review) stays, a unit
    /// removed here goes, a unit added or re-factored here wins.
    static func applying(
        _ edited: [BiomarkerUnitFactor],
        from original: [BiomarkerUnitFactor],
        onto fresh: [BiomarkerUnitFactor]
    ) -> [BiomarkerUnitFactor] {
        let removed = original.filter { kept in !edited.contains { same($0.unit, kept.unit) } }
        var out = fresh.filter { entry in !removed.contains { same($0.unit, entry.unit) } }
        for entry in edited where !original.contains(entry) {
            if let index = out.firstIndex(where: { same($0.unit, entry.unit) }) {
                out[index] = entry
            } else {
                out.append(entry)
            }
        }
        return Array(out.prefix(limit))
    }

    /// "1 mil/mm3 = 1,000 10³/µL", both units as a reader sees them.
    func line(markerUnit: String, locale: Locale = .current) -> String {
        let shown = factor.formatted(.number.precision(.significantDigits(1 ... 8)).locale(locale))
        return String(localized: "labs.units.factorLine \(LabUnit.display(unit)) \(shown) \(LabUnit.display(markerUnit))")
    }
}
