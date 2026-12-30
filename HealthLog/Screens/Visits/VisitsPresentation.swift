import Foundation

/// The words of the visit list and the visit page, from the visit alone.
/// Pure, so rows and labels are pinned by tests.
enum VisitsPresentation {
    /// The symbol of the visit destination: a booked time.
    static let symbol = "calendar.badge.clock"
    static let procedureSymbol = "bandage"

    /// Who the visit is with: the practice, else the doctor's name, else the
    /// kind ("Routinetermin"), so a row always has a title.
    static func title(_ visit: Visit) -> String {
        trimmed(visit.practitioner?.practice) ?? trimmed(visit.practitioner?.name) ?? kindName(visit.kind)
    }

    /// The row's meta line: a status that changes what the row means first
    /// ("Abgesagt"), then date and time, and the specialty. In the line rather
    /// than as the row's value, so a long specialty is never squeezed into a
    /// narrow column.
    static func detail(_ visit: Visit) -> String? {
        HLRowDetail.joined([rowStatus(visit), HLDateFormat.dateTime(visit.occurredAt), trimmed(visit.practitioner?.specialty)])
    }

    /// Only a status that changes what the row means (a visit that was called
    /// off or missed). Planned and done go without saying under "Upcoming"
    /// and "Past".
    static func rowStatus(_ visit: Visit) -> String? {
        switch visit.status {
        case "CANCELLED", "NO_SHOW": statusName(visit.status)
        default: nil
        }
    }

    /// The status as the page names it; an unknown one is left out.
    static func statusName(_ status: String?) -> String? {
        switch status {
        case "PLANNED": String(localized: "visit.status.planned")
        case "DONE": String(localized: "visit.status.done")
        case "CANCELLED": String(localized: "visit.status.cancelled")
        case "NO_SHOW": String(localized: "visit.status.noShow")
        default: nil
        }
    }

    /// Every kind the server knows; an unknown or missing one reads as a
    /// visit ("Arzttermin").
    static func kindName(_ kind: String?) -> String {
        switch kind {
        case "ROUTINE": String(localized: "visit.kind.routine")
        case "ACUTE": String(localized: "visit.kind.acute")
        case "SPECIALIST": String(localized: "visit.kind.specialist")
        case "PREVENTIVE": String(localized: "visit.kind.preventive")
        case "EMERGENCY": String(localized: "visit.kind.emergency")
        case "HOSPITAL": String(localized: "visit.kind.hospital")
        case "THERAPY": String(localized: "visit.kind.therapy")
        case "PROCEDURE": String(localized: "visit.kind.procedure")
        default: String(localized: "visit.kind.other")
        }
    }

    static func sideName(_ side: VisitSide) -> String {
        switch side {
        case .left: String(localized: "imaging.side.LEFT")
        case .right: String(localized: "imaging.side.RIGHT")
        case .both: String(localized: "imaging.side.BOTH")
        }
    }

    /// "Knie, links": where on the body, with its side; `nil` for neither.
    static func bodySite(_ visit: Visit) -> String? {
        HLRowDetail.joined([trimmed(visit.bodySite), visit.laterality.map(sideName)])
    }

    /// A procedure in its history: the site, else who the visit was with.
    static func procedureTitle(_ visit: Visit) -> String {
        trimmed(visit.bodySite) == nil ? title(visit) : bodySite(visit) ?? title(visit)
    }

    /// The day of a procedure and, beside its site, who it was with.
    static func procedureDetail(_ visit: Visit) -> String? {
        HLRowDetail.joined([
            HLDateFormat.date(visit.occurredAt, style: .abbreviated),
            trimmed(visit.bodySite) == nil ? nil : trimmed(visit.practitioner?.practice) ?? trimmed(visit.practitioner?.name)
        ])
    }

    /// Everything filed against the visit: the server's resolved list, else
    /// (before 1.43) what the visit's own links name.
    static func related(_ visit: Visit) -> [RelatedLink] {
        visit.related?.items ?? visit.links?.rows ?? []
    }

    /// The times the server takes: from 1900 to ten years ahead, an older or
    /// later one of the visit itself kept.
    static func pickerRange(keeping current: Date, now: Date = .now, calendar: Calendar = .current) -> ClosedRange<Date> {
        let first = calendar.wireDays.date(from: DateComponents(year: 1900, month: 1, day: 2)) ?? .distantPast
        let last = calendar.date(byAdding: DateComponents(year: 10, day: -3), to: now) ?? now
        return min(first, current) ... max(last, current)
    }

    /// One visit in a choice: who, and the day.
    static func choice(_ candidate: VisitSuggestions.Candidate) -> String {
        let who = trimmed(candidate.practitionerName) ?? kindName(candidate.kind)
        return HLRowDetail.joined([who, HLDateFormat.date(candidate.occurredAt, style: .abbreviated)]) ?? who
    }

    /// Reason or outcome as it is shown: the person's text with every line
    /// break kept, only blank space at the very start and end dropped;
    /// `nil` when nothing is left.
    static func note(_ text: String?) -> String? {
        guard let text else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let kept = normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }

    static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
