import Foundation

/// **Visits (HealthLog#2043)** — `GET /api/encounters` as the read-only visit
/// list reads it: the two arms the server resolves (`upcoming`, soonest first;
/// `past`, newest first), each row with when, who, the kind and status, and
/// the person's own reason and outcome.
///
/// Only what the list and the visit page show is decoded. Every field past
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

    public struct Practitioner: Codable, Sendable, Equatable, Hashable {
        public let name: String?
        public let specialty: String?
        public let practice: String?

        public init(name: String?, specialty: String?, practice: String?) {
            self.name = name
            self.specialty = specialty
            self.practice = practice
        }

        private enum CodingKeys: String, CodingKey { case name, specialty, practice }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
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
        outcome: String? = nil
    ) {
        self.id = id
        self.occurredAt = occurredAt
        self.status = status
        self.kind = kind
        self.practitioner = practitioner
        self.reason = reason
        self.outcome = outcome
    }

    private enum CodingKeys: String, CodingKey {
        case id, occurredAt, status, kind, practitioner, reason, outcome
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
    }
}
