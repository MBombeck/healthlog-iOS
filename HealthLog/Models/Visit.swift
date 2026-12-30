import Foundation

/// **Visits (HealthLog#2043, #279)** — `GET /api/encounters` as the visit
/// list reads it: the two arms the server resolves (`upcoming`, soonest first;
/// `past`, newest first), each row with when, who, the kind and status, the
/// person's own reason and outcome and what is filed against it.
///
/// Every field past
/// `id` and `occurredAt` is optional, so a key-rotation gap (`reason: null`),
/// a kind this build does not know or a newer server with more keys never
/// fails the list; a row without an `id` or a readable `occurredAt` is left
/// out. `Codable`, because the answer is kept in the SWR cache.
public struct VisitList: Codable, Sendable, Equatable {
    public let upcoming: [Visit]
    public let past: [Visit]

    public init(upcoming: [Visit] = [], past: [Visit] = []) {
        self.upcoming = upcoming
        self.past = past
    }

    private enum CodingKeys: String, CodingKey { case upcoming, past }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upcoming = ((try? c.decodeIfPresent([Lenient<Visit>].self, forKey: .upcoming)) ?? []).compactMap(\.value)
        past = ((try? c.decodeIfPresent([Lenient<Visit>].self, forKey: .past)) ?? []).compactMap(\.value)
    }
}

/// One visit, booked or done.
public struct Visit: Codable, Sendable, Equatable, Identifiable, Hashable {
    public let id: String
    public let occurredAt: Date
    /// `PLANNED`, `DONE`, `CANCELLED`, `NO_SHOW`, or a newer value as sent.
    public let status: String?
    /// `ROUTINE`, `SPECIALIST`, ... as sent.
    public let kind: String?
    public let practitioner: Practitioner?
    /// The person's own words, decrypted by the server; line breaks as typed.
    public let reason: String?
    public let outcome: String?
    /// Where on the body, on a procedure (server 1.40).
    public let bodySite: String?
    public let laterality: VisitSide?
    /// The treatment series this visit is a session of (server 1.50).
    public let series: EncounterSeriesRef?
    /// What is filed against the visit; `nil` when the answer did not say
    /// (a fresh create, a list an older build cached), and then an edit reads
    /// the visit first instead of unfiling anything.
    public internal(set) var links: VisitLinks?
    /// Every related record, resolved by the server; only the read of one
    /// visit carries it (server 1.43).
    public internal(set) var related: RelatedLinks?
    /// The questions for the visit (``VisitQuestionsContract``); `nil` from a
    /// server without them.
    public internal(set) var questions: [VisitQuestion]?

    public struct Practitioner: Codable, Sendable, Equatable, Hashable {
        public let id: String?
        public let name: String?
        public let specialty: String?
        public let practice: String?

        public init(id: String? = nil, name: String?, specialty: String?, practice: String?) {
            self.id = id
            self.name = name
            self.specialty = specialty
            self.practice = practice
        }

        private enum CodingKeys: String, CodingKey { case id, name, specialty, practice }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            specialty = try? c.decodeIfPresent(String.self, forKey: .specialty)
            practice = try? c.decodeIfPresent(String.self, forKey: .practice)
        }
    }

    public init(
        id: String,
        occurredAt: Date,
        status: String? = nil,
        kind: String? = nil,
        practitioner: Practitioner? = nil,
        reason: String? = nil,
        outcome: String? = nil,
        bodySite: String? = nil,
        laterality: VisitSide? = nil,
        series: EncounterSeriesRef? = nil,
        links: VisitLinks? = nil,
        related: RelatedLinks? = nil,
        questions: [VisitQuestion]? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.status = status
        self.kind = kind
        self.practitioner = practitioner
        self.reason = reason
        self.outcome = outcome
        self.bodySite = bodySite
        self.laterality = laterality
        self.series = series
        self.links = links
        self.related = related
        self.questions = questions
    }

    private enum CodingKeys: String, CodingKey {
        case id, occurredAt, status, kind, practitioner, reason, outcome, bodySite, laterality, series, links, related
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        occurredAt = try c.decode(Date.self, forKey: .occurredAt)
        status = try? c.decodeIfPresent(String.self, forKey: .status)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        practitioner = try? c.decodeIfPresent(Practitioner.self, forKey: .practitioner)
        reason = try? c.decodeIfPresent(String.self, forKey: .reason)
        outcome = try? c.decodeIfPresent(String.self, forKey: .outcome)
        bodySite = try? c.decodeIfPresent(String.self, forKey: .bodySite)
        laterality = try? c.decodeIfPresent(VisitSide.self, forKey: .laterality)
        series = try? c.decodeIfPresent(EncounterSeriesRef.self, forKey: .series)
        links = try? c.decodeIfPresent(VisitLinks.self, forKey: .links)
        related = c.contains(.related) ? try? c.decode(RelatedLinks.self, forKey: .related) : nil
        questions = (try? VisitQuestionsWire(from: decoder))?.questions
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(occurredAt, forKey: .occurredAt)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(practitioner, forKey: .practitioner)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(outcome, forKey: .outcome)
        try c.encodeIfPresent(bodySite, forKey: .bodySite)
        try c.encodeIfPresent(laterality, forKey: .laterality)
        try c.encodeIfPresent(series, forKey: .series)
        try c.encodeIfPresent(links, forKey: .links)
        try c.encodeIfPresent(related, forKey: .related)
        if questions != nil { try VisitQuestionsWire(questions: questions).encode(to: encoder) }
    }

    /// This row with what only the read of one visit knows.
    func adopting(_ detail: Visit?) -> Visit {
        guard let detail, detail.id == id else { return self }
        var merged = self
        merged.links = links ?? detail.links
        merged.related = related ?? detail.related
        merged.questions = questions ?? detail.questions
        return merged
    }

    /// The ids of the related records of one kind.
    func relatedIDs(_ kind: RelatedLink.Kind) -> [String] {
        related?.items.filter { $0.kind == kind }.map(\.recordID) ?? []
    }
}

/// The side of a procedure's body site, as the server names it.
public enum VisitSide: String, Codable, Sendable, CaseIterable, Hashable {
    case left = "LEFT"
    case right = "RIGHT"
    case both = "BOTH"
}

/// `links` of a visit: what was filed against it, resolved by the server. A
/// record the grant does not cover keeps its id and loses its label.
public struct VisitLinks: Codable, Sendable, Equatable, Hashable {
    public struct Target: Codable, Sendable, Equatable, Hashable {
        public let id: String
        public let label: String?
        public let date: String?

        public init(id: String, label: String? = nil, date: String? = nil) {
            self.id = id
            self.label = label
            self.date = date
        }

        private enum CodingKeys: String, CodingKey { case id, label, date }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            label = try? c.decodeIfPresent(String.self, forKey: .label)
            date = try? c.decodeIfPresent(String.self, forKey: .date)
        }
    }

    public let documents: [Target]
    public let labResults: [Target]
    public let conditions: [Target]

    public init(documents: [Target] = [], labResults: [Target] = [], conditions: [Target] = []) {
        self.documents = documents
        self.labResults = labResults
        self.conditions = conditions
    }

    /// The same links as rows, for a server that sends no `related` (before
    /// 1.43). A target without a label is one the grant withholds.
    var rows: [RelatedLink] {
        func rows(_ targets: [Target], _ kind: RelatedLink.Kind) -> [RelatedLink] {
            targets.compactMap { target in
                target.label.map { RelatedLink(kind: kind, recordID: target.id, label: $0, date: target.date) }
            }
        }
        return rows(documents, .document) + rows(labResults, .labResult) + rows(conditions, .conditionEpisode)
    }
}
