import Foundation

/// The server's bounds on a visit (`encounterCreateSchema`), so the form
/// refuses what the server would.
public enum VisitLimit {
    public static let reason = 2000
    public static let outcome = 4000
    public static let bodySite = 200
    /// Per family of filed records.
    public static let links = 100
}

/// What a server knows about visits, by its version. A server without the
/// field refuses it, so the form neither shows nor sends it.
public enum VisitServerSupport {
    /// `PROCEDURE`, `bodySite`, `laterality` and the procedure history.
    static let proceduresVersion = "1.40.0"
    /// `related` on one visit, and medications on its links route.
    static let relatedVersion = "1.43.0"

    public static func procedures(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.isAtLeast(proceduresVersion, defaults: defaults)
    }

    public static func related(defaults: UserDefaults = .standard) -> Bool {
        KnownServerVersion.isAtLeast(relatedVersion, defaults: defaults)
    }
}

/// The visit kinds and statuses, in the web form's order.
public enum VisitChoices {
    public static let statuses = ["PLANNED", "DONE", "CANCELLED", "NO_SHOW"]
    public static let kinds = [
        "ROUTINE", "ACUTE", "SPECIALIST", "PREVENTIVE", "EMERGENCY", "HOSPITAL", "THERAPY", "PROCEDURE", "OTHER"
    ]

    /// What the kind picker offers: no procedure on a server that does not
    /// know it, and always what the visit already is.
    static func kinds(keeping current: String?, procedures: Bool) -> [String] {
        var out = procedures ? kinds : kinds.filter { $0 != "PROCEDURE" }
        if let current, !out.contains(current) { out.append(current) }
        return out
    }
}

/// `POST /api/encounters`. Only the time is required; empty fields are left
/// out, so an older server never meets a key it refuses.
public struct VisitCreate: Encodable, Sendable, Equatable {
    public var occurredAt: Date
    public var status: String
    public var kind: String?
    public var practitionerId: String?
    public var reason: String?
    public var outcome: String?
    public var bodySite: String?
    public var laterality: VisitSide?
    public var seriesId: String?
    public var documentIds: [String]?
    public var labResultIds: [String]?
    public var episodeIds: [String]?

    public init(occurredAt: Date, status: String) {
        self.occurredAt = occurredAt
        self.status = status
    }
}

extension VisitLinks {
    /// What a new visit was filed with.
    init(filed body: VisitCreate) {
        func targets(_ ids: [String]?) -> [Target] {
            (ids ?? []).map { Target(id: $0) }
        }
        self.init(
            documents: targets(body.documentIds),
            labResults: targets(body.labResultIds),
            conditions: targets(body.episodeIds)
        )
    }
}

/// `PATCH /api/encounters/{id}`: only what changed; `null` clears a field, a
/// list replaces the whole family.
public struct VisitPatch: Encodable, Sendable, Equatable {
    public var occurredAt: RecordPatchField<Date> = .unchanged
    public var status: RecordPatchField<String> = .unchanged
    public var kind: RecordPatchField<String> = .unchanged
    public var practitionerId: RecordPatchField<String> = .unchanged
    public var reason: RecordPatchField<String> = .unchanged
    public var outcome: RecordPatchField<String> = .unchanged
    public var bodySite: RecordPatchField<String> = .unchanged
    public var laterality: RecordPatchField<VisitSide> = .unchanged
    public var seriesId: RecordPatchField<String> = .unchanged
    public var documentIds: [String]?
    public var labResultIds: [String]?
    public var episodeIds: [String]?

    public init() {}

    /// A body that names nothing is a `422`; the form does not send one.
    public var isEmpty: Bool {
        self == VisitPatch()
    }

    /// The field change from `old` to `new`.
    static func field<V: Equatable>(_ new: V?, _ old: V?) -> RecordPatchField<V> {
        if new == old { return .unchanged }
        return new.map { .set($0) } ?? .clear
    }

    private enum CodingKeys: String, CodingKey {
        case occurredAt, status, kind, practitionerId, reason, outcome, bodySite, laterality, seriesId
        case documentIds, labResultIds, episodeIds
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try occurredAt.encode(into: &c, forKey: .occurredAt)
        try status.encode(into: &c, forKey: .status)
        try kind.encode(into: &c, forKey: .kind)
        try practitionerId.encode(into: &c, forKey: .practitionerId)
        try reason.encode(into: &c, forKey: .reason)
        try outcome.encode(into: &c, forKey: .outcome)
        try bodySite.encode(into: &c, forKey: .bodySite)
        try laterality.encode(into: &c, forKey: .laterality)
        try seriesId.encode(into: &c, forKey: .seriesId)
        try c.encodeIfPresent(documentIds, forKey: .documentIds)
        try c.encodeIfPresent(labResultIds, forKey: .labResultIds)
        try c.encodeIfPresent(episodeIds, forKey: .episodeIds)
    }
}

/// `POST` and `DELETE /api/encounters/{id}/links`: files records against a
/// visit or takes them off. Both may be repeated without harm.
struct VisitLinkWrite: Encodable, Sendable, Equatable {
    let targetKind: RelatedLink.Kind
    let targetIds: [String]
}

/// `GET /api/encounters/suggest`: the visits a record of that day may belong
/// to. The rule is the server's (a week around the day, planned or done).
public struct VisitSuggestions: Decodable, Sendable, Equatable {
    public struct Candidate: Decodable, Sendable, Equatable, Identifiable, Hashable {
        public let id: String
        public let occurredAt: Date
        public let kind: String?
        public let practitionerName: String?

        public init(id: String, occurredAt: Date, kind: String?, practitionerName: String?) {
            self.id = id
            self.occurredAt = occurredAt
            self.kind = kind
            self.practitionerName = practitionerName
        }
    }

    public let candidates: [Candidate]
    /// The one visit the server is sure enough of to choose it ahead; never
    /// one of several.
    public let preselected: String?

    public static let none = VisitSuggestions(candidates: [], preselected: nil)

    init(candidates: [Candidate], preselected: String?) {
        self.candidates = candidates
        self.preselected = preselected
    }

    private enum CodingKeys: String, CodingKey { case kind, encounter, encounters }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try? c.decode(String.self, forKey: .kind) {
        case "one":
            let only = try c.decode(Candidate.self, forKey: .encounter)
            candidates = [only]
            preselected = only.id
        case "many":
            let rows = (try? c.decode([Lenient<Candidate>].self, forKey: .encounters)) ?? []
            candidates = rows.compactMap(\.value)
            preselected = nil
        default:
            candidates = []
            preselected = nil
        }
    }
}

/// `GET /api/encounters/procedures`: the procedures that took place, newest
/// first.
struct ProcedureHistory: Decodable, Sendable, Equatable {
    let procedures: [Visit]

    private enum CodingKeys: String, CodingKey { case procedures }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        procedures = try c.decode([Lenient<Visit>].self, forKey: .procedures).compactMap(\.value)
    }
}

/// What a reader of a shared record may do with its visits and its address
/// book: both ride the profile section; a new entry needs WRITE, an edit and
/// a delete MANAGE.
public struct VisitPermissions: Equatable, Sendable {
    public let canAdd: Bool
    public let canManage: Bool
    public let canPickDocuments: Bool
    public let canPickLabs: Bool
    public let canPickConditions: Bool
    /// The links route answers only the record's owner: a document filed from
    /// its own page, and the medications of a visit.
    public let canFileDirectly: Bool

    public static let owner = VisitPermissions(active: nil)

    public init(active: AccountAccessEntry?) {
        guard let active else {
            canAdd = true
            canManage = true
            canPickDocuments = true
            canPickLabs = true
            canPickConditions = true
            canFileDirectly = true
            return
        }
        canAdd = active.allows(section: .profile, write: true)
        canManage = active.level == .manage && canAdd
        canPickDocuments = active.allows(section: .documents, write: false)
        canPickLabs = active.allows(section: .labs, write: false)
        canPickConditions = active.allows(section: .illness, write: false)
        canFileDirectly = false
    }
}
