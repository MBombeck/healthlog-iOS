import Foundation

/// The words the series surfaces use (#195), the web's
/// (`treatment-series-labels.ts`, `treatmentSeries.*` and `encounters.*`).
/// Every number is the server's; nothing here counts. Pure, so it is tested
/// without a view.
enum TreatmentSeriesWording {
    static func title(_ title: String?) -> String {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? String(localized: "series.untitled") : trimmed
    }

    /// The status pill, `nil` for a status this build does not know. A
    /// series past its last valid day is over like any other finished course
    /// (#229, web #1988): `expired` still arrives on the wire but reads
    /// "Completed"; the count beside it says whether sessions were left.
    static func status(_ status: TreatmentSeriesStatus) -> String? {
        switch status {
        case .planned: String(localized: "series.status.planned")
        case .active: String(localized: "series.status.active")
        case .completed, .expired: String(localized: "series.status.completed")
        case .unknown: nil
        }
    }

    /// The web's tones: only a running series is marked. A finished one is
    /// neutral like an ended medication, however it ended; running out of a
    /// prescription is not a warning (#229).
    static func tone(_ status: TreatmentSeriesStatus) -> HLBadge.Tone {
        switch status {
        case .planned, .completed, .expired, .unknown: .neutral
        case .active: .info
        }
    }

    /// "4 von 6", or the count alone for an open-ended series.
    static func progress(done: Int, planned: Int?) -> String {
        if let planned { return String(localized: "series.progress \(done) \(planned)") }
        return String(localized: "series.sessionsDone \(done)")
    }

    /// The bar under the progress, `nil` for an open-ended series.
    static func progressFraction(done: Int, planned: Int?) -> Double? {
        guard let planned, planned > 0 else { return nil }
        return min(1, max(0, Double(done) / Double(planned)))
    }

    /// "Sitzung 3 von 6" for a visit; `nil` for a cancelled or missed one,
    /// which has no number.
    static func session(_ ref: EncounterSeriesRef) -> String? {
        guard let number = ref.sessionNumber else { return nil }
        if let planned = ref.plannedSessions {
            return String(localized: "series.sessionOf \(number) \(planned)")
        }
        return String(localized: "series.session \(number)")
    }

    /// The card's last line, as on the web: the next session when one is
    /// booked, else the last valid day while the series runs or waits.
    static func meta(_ series: TreatmentSeriesDTO) -> String? {
        if let next = series.nextSessionAt {
            return String(localized: "series.next \(HLDateFormat.dateTime(next))")
        }
        guard series.isOpen, let until = series.validUntil.flatMap({ day($0) }) else { return nil }
        return String(localized: "series.validUntil \(until)")
    }

    /// The summary line on the series page: who gives it, since when, until
    /// when.
    static func summary(_ series: TreatmentSeriesDTO) -> String? {
        HLRowDetail.joined([
            series.performer?.displayName,
            series.firstSessionAt.map { String(localized: "series.firstSession \(HLDateFormat.date($0, style: .abbreviated))") },
            series.validUntil.flatMap { day($0) }.map { String(localized: "series.validUntil \($0)") }
        ])
    }

    /// A `YYYY-MM-DD` key in the user's date style.
    static func day(_ key: String) -> String? {
        TreatmentSeriesDraft.date(key).map { HLDateFormat.date($0, style: .abbreviated) }
    }

    static func visitStatus(_ raw: String?) -> String? {
        switch raw {
        case "PLANNED": String(localized: "visit.status.planned")
        case "DONE": String(localized: "visit.status.done")
        case "CANCELLED": String(localized: "visit.status.cancelled")
        case "NO_SHOW": String(localized: "visit.status.noShow")
        default: nil
        }
    }

    static func kind(_ raw: String) -> String {
        switch raw {
        case "ROUTINE": String(localized: "series.kind.routine")
        case "ACUTE": String(localized: "series.kind.acute")
        case "SPECIALIST": String(localized: "series.kind.specialist")
        case "PREVENTIVE": String(localized: "series.kind.preventive")
        case "EMERGENCY": String(localized: "series.kind.emergency")
        case "HOSPITAL": String(localized: "series.kind.hospital")
        case "THERAPY": String(localized: "series.kind.therapy")
        case "PROCEDURE": String(localized: "series.kind.procedure")
        default: String(localized: "series.kind.other")
        }
    }

    /// The message a visit write shows for `error`: the calm sentence for a
    /// series that is gone, the save failure otherwise.
    static func visitSaveError(_ error: Error) -> String {
        TreatmentSeriesRefusal.isSeriesNotFound(error)
            ? String(localized: "series.notFound")
            : String(localized: "visit.form.saveFailed")
    }
}
