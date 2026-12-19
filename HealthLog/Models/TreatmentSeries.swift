import Foundation

/// **Server 1.50 B (#195)**: a treatment series, a course of several
/// visits such as a physiotherapy prescription for six sessions
/// (`GET /api/treatment-series`, `TreatmentSeries` in the OpenAPI document).
///
/// Everything about progress is the server's: `status`, `sessions`,
/// `firstSessionAt`, `lastSessionAt` and `nextSessionAt` are read and shown,
/// never counted or derived here. The decode is lenient like the visit rows:
/// past `id` every field is optional, every enum is open, so a key-rotation
/// gap (`null` title) or a newer value never costs the list.
public struct TreatmentSeriesDTO: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    /// Decrypted; `nil` on a key-rotation gap.
    public let title: String?
    /// The visit kind the sessions are (`THERAPY` by default), as sent.
    public let kind: String?
    /// The count the prescription covers; `nil` for an open-ended series.
    public let plannedSessions: Int?
    /// `YYYY-MM-DD`.
    public let startsOn: String?
    /// `YYYY-MM-DD`, inclusive.
    public let validUntil: String?
    /// `YYYY-MM-DD`; set once the series was ended by hand.
    public let endedOn: String?
    public let status: TreatmentSeriesStatus
    public let sessions: TreatmentSeriesSessions?
    public let firstSessionAt: Date?
    public let lastSessionAt: Date?
    public let nextSessionAt: Date?
    public let prescriber: SeriesPractitioner?
    public let performer: SeriesPractitioner?
    /// The conditions the series treats, in link order (server 1.51, dev
    /// #239). A server before 1.51 sends only `condition`; then this holds
    /// that one, so every reader looks here alone.
    public let conditions: [SeriesLinkedCondition]
    /// Deprecated since 1.51 (removed in 1.52): the first of `conditions`.
    public let condition: SeriesLinkedCondition?
    public let note: String?
    /// The detail read only: every live session, oldest first.
    public let visits: [EncounterDTO]

    public init(
        id: String,
        title: String?,
        kind: String? = "THERAPY",
        plannedSessions: Int?,
        startsOn: String?,
        validUntil: String? = nil,
        endedOn: String? = nil,
        status: TreatmentSeriesStatus,
        sessions: TreatmentSeriesSessions?,
        firstSessionAt: Date? = nil,
        lastSessionAt: Date? = nil,
        nextSessionAt: Date? = nil,
        prescriber: SeriesPractitioner? = nil,
        performer: SeriesPractitioner? = nil,
        condition: SeriesLinkedCondition? = nil,
        conditions: [SeriesLinkedCondition]? = nil,
        note: String? = nil,
        visits: [EncounterDTO] = []
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.plannedSessions = plannedSessions
        self.startsOn = startsOn
        self.validUntil = validUntil
        self.endedOn = endedOn
        self.status = status
        self.sessions = sessions
        self.firstSessionAt = firstSessionAt
        self.lastSessionAt = lastSessionAt
        self.nextSessionAt = nextSessionAt
        self.prescriber = prescriber
        self.performer = performer
        self.conditions = conditions ?? condition.map { [$0] } ?? []
        self.condition = condition ?? self.conditions.first
        self.note = note
        self.visits = visits
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, kind, plannedSessions, startsOn, validUntil, endedOn, status, sessions
        case firstSessionAt, lastSessionAt, nextSessionAt, prescriber, performer, conditions, condition, note, visits
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        kind = try? c.decodeIfPresent(String.self, forKey: .kind)
        plannedSessions = try? c.decodeIfPresent(Int.self, forKey: .plannedSessions)
        startsOn = try? c.decodeIfPresent(String.self, forKey: .startsOn)
        validUntil = try? c.decodeIfPresent(String.self, forKey: .validUntil)
        endedOn = try? c.decodeIfPresent(String.self, forKey: .endedOn)
        status = TreatmentSeriesStatus(raw: try? c.decodeIfPresent(String.self, forKey: .status))
        sessions = try? c.decodeIfPresent(TreatmentSeriesSessions.self, forKey: .sessions)
        firstSessionAt = try? c.decodeIfPresent(Date.self, forKey: .firstSessionAt)
        lastSessionAt = try? c.decodeIfPresent(Date.self, forKey: .lastSessionAt)
        nextSessionAt = try? c.decodeIfPresent(Date.self, forKey: .nextSessionAt)
        prescriber = try? c.decodeIfPresent(SeriesPractitioner.self, forKey: .prescriber)
        performer = try? c.decodeIfPresent(SeriesPractitioner.self, forKey: .performer)
        let single = try? c.decodeIfPresent(SeriesLinkedCondition.self, forKey: .condition)
        // `conditions` when the server sends it (1.51), else the one
        // `condition` of an older server; one unreadable entry drops alone.
        if let list = try? c.decodeIfPresent([Lenient<SeriesLinkedCondition>].self, forKey: .conditions) {
            conditions = list.compactMap(\.value)
        } else {
            conditions = single.map { [$0] } ?? []
        }
        condition = single ?? conditions.first
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        let rows = (try? c.decodeIfPresent([Lenient<EncounterDTO>].self, forKey: .visits)) ?? []
        visits = rows.compactMap(\.value)
    }

    /// Whether the series is still running or yet to begin (the server lists
    /// these first).
    public var isOpen: Bool {
        status == .planned || status == .active
    }
}

/// `status`, derived by the server (first match wins: completed, expired,
/// planned, active). A value this build does not know is kept as sent and
/// shown without a label of its own.
public enum TreatmentSeriesStatus: Equatable, Hashable, Sendable {
    case planned
    case active
    case completed
    case expired
    case unknown(String)

    init(raw: String?) {
        switch raw {
        case "PLANNED": self = .planned
        case "ACTIVE": self = .active
        case "COMPLETED": self = .completed
        case "EXPIRED": self = .expired
        default: self = .unknown(raw ?? "")
        }
    }
}

/// `sessions`, counted by the server on every read.
public struct TreatmentSeriesSessions: Decodable, Sendable, Equatable, Hashable {
    /// Took place.
    public let done: Int
    /// `PLANNED` and still ahead.
    public let booked: Int
    /// Cancelled or missed; used up nothing.
    public let cancelled: Int
    /// Planned minus done, never below zero; `nil` for an open-ended series.
    public let remaining: Int?

    public init(done: Int, booked: Int, cancelled: Int, remaining: Int?) {
        self.done = done
        self.booked = booked
        self.cancelled = cancelled
        self.remaining = remaining
    }

    private enum CodingKeys: String, CodingKey { case done, booked, cancelled, remaining }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        done = (try? c.decodeIfPresent(Int.self, forKey: .done)) ?? 0
        booked = (try? c.decodeIfPresent(Int.self, forKey: .booked)) ?? 0
        cancelled = (try? c.decodeIfPresent(Int.self, forKey: .cancelled)) ?? 0
        remaining = try? c.decodeIfPresent(Int.self, forKey: .remaining)
    }
}

/// An address-book entry as the series names it (who ordered, who gives it).
public struct SeriesPractitioner: Decodable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String?
    public let specialty: String?
    public let practice: String?

    public init(id: String, name: String?, specialty: String? = nil, practice: String? = nil) {
        self.id = id
        self.name = name
        self.specialty = specialty
        self.practice = practice
    }

    private enum CodingKeys: String, CodingKey { case id, name, specialty, practice }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        specialty = try? c.decodeIfPresent(String.self, forKey: .specialty)
        practice = try? c.decodeIfPresent(String.self, forKey: .practice)
    }

    /// The name, else the practice, as the address book holds them.
    public var displayName: String? {
        [name, practice]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

/// One of `conditions` (`EncounterLinkedTarget`): an illness the series
/// treats. `redacted` with no label when the grant does not cover the
/// illness section.
public struct SeriesLinkedCondition: Decodable, Sendable, Equatable, Hashable {
    public let id: String
    public let label: String?
    /// `YYYY-MM-DD`, the day the illness began.
    public let date: String?
    public let redacted: Bool

    public init(id: String, label: String?, date: String? = nil, redacted: Bool = false) {
        self.id = id
        self.label = label
        self.date = date
        self.redacted = redacted
    }

    private enum CodingKeys: String, CodingKey { case id, label, date, redacted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try? c.decodeIfPresent(String.self, forKey: .label)
        date = try? c.decodeIfPresent(String.self, forKey: .date)
        redacted = (try? c.decodeIfPresent(Bool.self, forKey: .redacted)) == true
    }

    /// The label the person may see: none for a redacted or unnamed one.
    public var visibleLabel: String? {
        guard !redacted, let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty else { return nil }
        return label
    }
}

/// `Encounter.series` (`EncounterSeriesRef`): the series a visit is one
/// session of, resolved so the app says "session 3 of 6" without counting.
public struct EncounterSeriesRef: Decodable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String?
    /// 1-based in time order over the sessions that took place or are booked;
    /// `nil` for a cancelled or missed one.
    public let sessionNumber: Int?
    public let plannedSessions: Int?

    public init(id: String, title: String?, sessionNumber: Int?, plannedSessions: Int?) {
        self.id = id
        self.title = title
        self.sessionNumber = sessionNumber
        self.plannedSessions = plannedSessions
    }

    private enum CodingKeys: String, CodingKey { case id, title, sessionNumber, plannedSessions }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        sessionNumber = try? c.decodeIfPresent(Int.self, forKey: .sessionNumber)
        plannedSessions = try? c.decodeIfPresent(Int.self, forKey: .plannedSessions)
    }
}

/// `data` of `GET /api/treatment-series`.
public struct TreatmentSeriesList: Decodable, Sendable, Equatable {
    public let series: [TreatmentSeriesDTO]

    public init(series: [TreatmentSeriesDTO]) {
        self.series = series
    }

    private enum CodingKeys: String, CodingKey { case series }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = (try? c.decodeIfPresent([Lenient<TreatmentSeriesDTO>].self, forKey: .series)) ?? []
        series = rows.compactMap(\.value)
    }
}

// MARK: - Writes

/// The visit kinds a series (and a visit) can be, in the server's order.
public enum TreatmentSeriesKind {
    public static let all = [
        "THERAPY", "ROUTINE", "SPECIALIST", "PREVENTIVE", "ACUTE", "EMERGENCY", "HOSPITAL", "PROCEDURE", "OTHER"
    ]
}

/// One edit of a series: `POST /api/treatment-series` (every field the form
/// holds) or `PATCH /api/treatment-series/{id}` (only what changed; an
/// explicit `null` clears). The same body type serves both, because the
/// create schema is the update schema without `endedOn`.
public struct TreatmentSeriesWrite: Encodable, Sendable, Equatable {
    public var title: RecordPatchField<String> = .unchanged
    public var kind: RecordPatchField<String> = .unchanged
    public var plannedSessions: RecordPatchField<Int> = .unchanged
    public var startsOn: RecordPatchField<String> = .unchanged
    public var validUntil: RecordPatchField<String> = .unchanged
    public var endedOn: RecordPatchField<String> = .unchanged
    public var prescriberId: RecordPatchField<String> = .unchanged
    public var performerId: RecordPatchField<String> = .unchanged
    /// Deprecated since 1.51: the one condition a server without
    /// `care.treatment-series-conditions` takes. Never sent with `episodeIds`.
    public var episodeId: RecordPatchField<String> = .unchanged
    /// The whole condition set (1.51, replace semantics; `[]` unlinks all).
    public var episodeIds: RecordPatchField<[String]> = .unchanged
    public var note: RecordPatchField<String> = .unchanged

    public init() {}

    /// A body that names nothing is a 422 on the server; the form does not
    /// send one.
    public var isEmpty: Bool {
        self == TreatmentSeriesWrite()
    }

    private enum CodingKeys: String, CodingKey {
        case title, kind, plannedSessions, startsOn, validUntil, endedOn, prescriberId, performerId, episodeId, episodeIds, note
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try title.encode(into: &c, forKey: .title)
        try kind.encode(into: &c, forKey: .kind)
        try plannedSessions.encode(into: &c, forKey: .plannedSessions)
        try startsOn.encode(into: &c, forKey: .startsOn)
        try validUntil.encode(into: &c, forKey: .validUntil)
        try endedOn.encode(into: &c, forKey: .endedOn)
        try prescriberId.encode(into: &c, forKey: .prescriberId)
        try performerId.encode(into: &c, forKey: .performerId)
        try episodeId.encode(into: &c, forKey: .episodeId)
        try episodeIds.encode(into: &c, forKey: .episodeIds)
        try note.encode(into: &c, forKey: .note)
    }
}

/// A visit filed or booked from a series (`POST /api/encounters`). Only the
/// fields this surface asks for; `seriesId` is sent only to a server that
/// knows series, because 1.49 refuses an unknown key.
public struct SeriesVisitCreate: Encodable, Sendable, Equatable {
    public let occurredAt: Date
    public let status: String
    public let kind: String?
    public let seriesId: String?

    public init(occurredAt: Date, status: String, kind: String?, seriesId: String?) {
        self.occurredAt = occurredAt
        self.status = status
        self.kind = kind
        self.seriesId = seriesId
    }

    private enum CodingKeys: String, CodingKey { case occurredAt, status, kind, seriesId }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(occurredAt, forKey: .occurredAt)
        try c.encode(status, forKey: .status)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(seriesId, forKey: .seriesId)
    }
}

/// An edit of a visit from this surface (`PATCH /api/encounters/{id}`): its
/// time, its status and its series. `seriesId: null` takes the visit out of
/// its series.
public struct SeriesVisitUpdate: Encodable, Sendable, Equatable {
    public var occurredAt: RecordPatchField<Date> = .unchanged
    public var status: RecordPatchField<String> = .unchanged
    public var seriesId: RecordPatchField<String> = .unchanged

    public init(
        occurredAt: RecordPatchField<Date> = .unchanged,
        status: RecordPatchField<String> = .unchanged,
        seriesId: RecordPatchField<String> = .unchanged
    ) {
        self.occurredAt = occurredAt
        self.status = status
        self.seriesId = seriesId
    }

    public var isEmpty: Bool {
        self == SeriesVisitUpdate()
    }

    private enum CodingKeys: String, CodingKey { case occurredAt, status, seriesId }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try occurredAt.encode(into: &c, forKey: .occurredAt)
        try status.encode(into: &c, forKey: .status)
        try seriesId.encode(into: &c, forKey: .seriesId)
    }
}

/// The refusal a visit write gets when its `seriesId` names no series of the
/// caller's (404 `encounter.series-not-found`), e.g. one deleted on the web
/// while the sheet was open.
public enum TreatmentSeriesRefusal {
    public static let seriesNotFoundCode = "encounter.series-not-found"
    /// A series write naming a condition that is gone, foreign or in the
    /// trash (404, server 1.51); nothing was written.
    public static let conditionNotFoundCode = "treatment_series.condition-not-found"

    public static func isConditionNotFound(_ error: Error) -> Bool {
        guard case let HLError.server(status, code, _) = error else { return false }
        return status == 404 && code == conditionNotFoundCode
    }

    public static func isSeriesNotFound(_ error: Error) -> Bool {
        guard case let HLError.server(status, code, _) = error else { return false }
        return status == 404 && code == seriesNotFoundCode
    }
}
