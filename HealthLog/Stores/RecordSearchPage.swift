import Foundation

/// Where a search hit opens (#289), read from the web path the server
/// sends with it. One value for every kind: the phone pushes it onto the
/// stack the search stands on, a wide window opens it in its own place
/// (``AppRouter/openSearchPage(_:)``).
///
/// The path decides, not the kind, so a kind the server adds later opens as
/// soon as it points at a page listed here. A path that names no page of the
/// app has none, and its hit is not shown.
enum RecordSearchPage: Hashable, Sendable {
    /// A visit, an illness, a document, a medication or a vaccination: the
    /// page the "Related" rows open as well.
    case record(RelatedLink)
    /// A lab marker, by its catalogue id or by its printed name.
    case labMarker(id: String?, name: String)
    case imagingExam(id: String)
    case workout(id: String)
    /// The mood history, where the notes on mood entries stand.
    case moodHistory
    /// The page of an area, for an entry without a page of its own.
    case area(SidebarDestination)

    /// The page behind `path`; `title` heads it until the record is read.
    init?(path: String, title: String, day: String? = nil) {
        guard DeepLinkRoute.isSafePushPath(path), let components = URLComponents(string: path) else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        guard let page = parts.first else { return nil }
        let query = Dictionary(
            (components.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { first, _ in first }
        )
        if let record = Self.record(page: page, parts: parts, query: query, title: title, day: day) {
            self = record
        } else if let area = Self.areas[page] {
            self = .area(area)
        } else if page == "mood" {
            self = .moodHistory
        } else {
            return nil
        }
    }

    /// The path of one record: `/illness/<id>`, `/documents?doc=<id>`.
    private static func record(
        page: String,
        parts: [String],
        query: [String: String],
        title: String,
        day: String?
    ) -> RecordSearchPage? {
        let second = parts.count == 2 ? recordID(parts[1]) : nil
        func link(_ kind: RelatedLink.Kind, _ id: String?) -> RecordSearchPage? {
            id.map { .record(RelatedLink(kind: kind, recordID: $0, label: title, date: day)) }
        }
        switch page {
        case "checkups", "care": return link(.encounter, recordID(query["visit"]))
        case "illness": return link(.conditionEpisode, second)
        case "documents": return link(.document, recordID(query["doc"]))
        case "medications": return link(.medication, second)
        case "vaccinations": return link(.vaccination, recordID(query["dose"]))
        case "imaging": return recordID(query["exam"]).map { .imagingExam(id: $0) }
        case "labs":
            if let second { return .labMarker(id: second, name: title) }
            return query["analyte"].flatMap { $0.isEmpty ? nil : .labMarker(id: nil, name: $0) }
        case "insights" where parts.count == 3 && parts[1] == "workouts":
            return recordID(parts[2]).map { .workout(id: $0) }
        default: return nil
        }
    }

    /// The pages that hold a whole area.
    private static let areas: [String: SidebarDestination] = [
        "checkups": .checkups,
        "care": .visits,
        "illness": .illness,
        "documents": .documents,
        "vaccinations": .vaccinations,
        "labs": .labs,
        "imaging": .imaging,
        "measurements": .measurements,
        "seizures": .seizures,
        "cycle": .cycle,
        "mental-wellbeing": .mentalWellbeing,
        "timeline": .timeline
    ]

    /// An id only when it passes the allowlist every link into the app passes.
    private static func recordID(_ raw: String?) -> String? {
        guard let raw, DeepLinkRoute.isAllowedRecordId(raw) else { return nil }
        return raw
    }

    /// The page reads a route that knows the person's own record only
    /// (`APIClient.recordRoute` files it as `.actor`). Opened from the search of
    /// a shared record it would look for the entry in the wrong one.
    var isOwnRecordOnly: Bool {
        if case .workout = self { return true }
        return false
    }

    /// The place of the sidebar the page belongs to; `nil` for one that lives
    /// in the medications tab or has no place of its own.
    var sidebarDestination: SidebarDestination? {
        switch self {
        case let .record(link):
            switch link.kind {
            case .encounter: .visits
            case .conditionEpisode: .illness
            case .document: .documents
            case .vaccination: .vaccinations
            case .labResult: .labs
            case .medication: nil
            }
        case .labMarker: .labs
        case .imagingExam: .imaging
        case .workout: .workouts
        case .moodHistory: nil
        case let .area(area): area
        }
    }
}

extension RecordSearchHit {
    /// The page the hit opens, `nil` when the app has none for it.
    var page: RecordSearchPage? {
        RecordSearchPage(path: path, title: title?.text ?? "", day: day)
    }
}
