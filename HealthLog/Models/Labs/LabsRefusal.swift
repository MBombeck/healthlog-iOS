import Foundation

/// #126 P2 / 3.5 (v1.42.3) and #130 (v1.43) — the lab refusals whose reason the
/// app turns into its own sentence (the server's prose is written for the web).
public enum LabsRefusal {
    /// `422 labs.unit.mismatch`: a numeric reading in a unit the server cannot
    /// convert to the marker's (`meta.reason`: `unknown_analyte`,
    /// `unknown_unit`, `not_finite`). Nothing was written.
    public static let unitMismatch = "labs.unit.mismatch"
    /// `409 labs.biomarker.alias.taken`: `meta.alias` is already another
    /// marker's name or alias.
    public static let aliasTaken = "labs.biomarker.alias.taken"
    /// `404 labs.biomarker.notFound`; with `meta.mergedInto` the marker was
    /// merged into that one.
    public static let markerNotFound = "labs.biomarker.notFound"
    /// `422 labs.biomarker.merge.unitMismatch` (`meta.sources`).
    public static let mergeUnitMismatch = "labs.biomarker.merge.unitMismatch"
    /// `422 labs.biomarker.merge.invalid`.
    public static let mergeInvalid = "labs.biomarker.merge.invalid"
    /// `422 biomarkers.unit.locked`: a unit change on a marker whose numeric
    /// readings lock its real unit. From server 1.50 a marker without a unit
    /// (empty or `"1"`) is never locked.
    public static let unitLocked = "biomarkers.unit.locked"
    /// `422 labs.unit.unset` (`meta.reason` `marker_unit_unset`, server 1.50):
    /// a reading for a marker without a unit that already holds numbers. The
    /// person sets the marker's unit, then saves the reading again.
    public static let unitUnset = "labs.unit.unset"
    /// Server 1.51 (#221) — `422` on `PUT /api/biomarkers/{id}` with
    /// `units`: the marker has no unit for a factor to point into.
    public static let unitsMarkerUnitUnset = "biomarkers.units.marker_unit_unset"
    /// `422`: a listed unit is the marker's own (`meta.unit` names it).
    public static let unitsSameAsMarker = "biomarkers.units.same_as_marker_unit"
    /// `422`: a unit is listed twice, spelling aside (`meta.unit` names it).
    public static let unitsDuplicate = "biomarkers.units.duplicate"

    /// The sentence for a lab refusal, or `nil` for anything else (the caller
    /// keeps its generic copy then).
    public static func sentence(for error: Error) -> String? {
        guard let error = error as? HLError else { return nil }
        switch error {
        case let .refusedWithReason(code, reason) where code == unitMismatch:
            return unitMismatchSentence(reason: reason)
        case let .refusedWithReason(code, alias) where code == aliasTaken:
            return String(localized: "labs.refusal.aliasTaken \(alias)")
        case let .refusedWithReason(code, _) where code == markerNotFound:
            return String(localized: "labs.refusal.merged")
        case let .server(_, code?, _) where code == mergeUnitMismatch:
            return String(localized: "labs.refusal.mergeUnitMismatch")
        case let .server(_, code?, _) where code == mergeInvalid:
            return String(localized: "labs.refusal.mergeInvalid")
        case let .server(_, code?, _) where code == unitLocked:
            return String(localized: "labs.refusal.unitLocked")
        case let .server(_, code?, _) where code == unitUnset:
            return String(localized: "labs.refusal.unitUnset")
        default:
            return unitsSentence(for: error)
        }
    }

    /// Server 1.51 (#221) — the sentence for a refused set of further
    /// units, naming the unit where `meta.unit` does; `nil` for anything else.
    static func unitsSentence(for error: HLError) -> String? {
        switch error {
        case let .refusedWithReason(code, unit) where code == unitsSameAsMarker:
            String(localized: "labs.units.sameAsMarker \(LabUnit.display(unit))")
        case let .refusedWithReason(code, unit) where code == unitsDuplicate:
            String(localized: "labs.units.duplicate \(LabUnit.display(unit))")
        case let .server(_, code?, _) where code == unitsSameAsMarker:
            String(localized: "labs.units.sameAsMarker.unnamed")
        case let .server(_, code?, _) where code == unitsDuplicate:
            String(localized: "labs.units.duplicate.unnamed")
        case let .server(_, code?, _) where code == unitsMarkerUnitUnset:
            String(localized: "labs.units.markerUnitUnset")
        default:
            nil
        }
    }

    /// One sentence per `labs.unit.mismatch` reason; an unknown reason gets
    /// the general one, never a guess.
    public static func unitMismatchSentence(reason: String) -> String {
        switch reason {
        case "unknown_analyte": String(localized: "labs.refusal.unit.unknownAnalyte")
        case "unknown_unit": String(localized: "labs.refusal.unit.unknownUnit")
        case "not_finite": String(localized: "labs.refusal.unit.notFinite")
        default: String(localized: "labs.refusal.unit.general")
        }
    }

    /// The sentence for a row a scan's commit left out (`skipped[].reason`).
    /// A repeat needs none: the row carries its badge.
    static func skippedSentence(reason: String) -> String? {
        switch reason {
        case "unit_mismatch": unitMismatchSentence(reason: "")
        case "unknown_biomarker": String(localized: "labs.refusal.merged")
        default: nil
        }
    }

    /// `true` for `labs.unit.unset`: the fix is the marker's unit.
    public static func isMarkerUnitUnset(_ error: Error) -> Bool {
        if case let HLError.server(_, code?, _) = error { return code == unitUnset }
        return false
    }

    /// The marker whose unit a `labs.unit.unset` asks for: the linked one,
    /// else the one the free-text analyte resolves to by name or spelling
    /// (the server resolves it the same way). `nil` when none is known.
    static func markerNeedingUnit(linkedId: String?, analyte: String, in markers: [BiomarkerDTO]) -> BiomarkerDTO? {
        if let linkedId { return markers.first { $0.id == linkedId } }
        let wanted = analyte.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        let matches: (String) -> Bool = { $0.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return markers.first { matches($0.name) || $0.aliases.contains(where: matches) }
    }

    /// The marker a merged one went into, from a `404` with `meta.mergedInto`.
    public static func mergedTarget(of error: Error) -> String? {
        if case let HLError.refusedWithReason(code, target) = error, code == markerNotFound {
            return target
        }
        return nil
    }
}
