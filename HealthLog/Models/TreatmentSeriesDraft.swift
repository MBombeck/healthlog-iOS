import Foundation

/// The series form's state (#195), in the web form's order: title,
/// planned sessions, kind, start, valid until, ordered by, given by,
/// condition, note. Pure, so the bodies it sends are tested without a sheet.
///
/// A new series sends what the form holds. An edit sends only what changed
/// (`PATCH`: an omitted key stays as it is, `null` clears it), so a field the
/// app does not show, or a person it cannot list, is never touched.
public struct TreatmentSeriesDraft: Equatable, Sendable {
    public var title = ""
    public var kind = "THERAPY"
    /// `nil` is open-ended.
    public var plannedSessions: Int? = 6
    public var startsOn: Date
    public var validUntil: Date?
    public var prescriberId: String?
    public var performerId: String?
    /// The one condition, for a server without
    /// `care.treatment-series-conditions`.
    public var episodeId: String?
    /// The condition set in link order, for a server with the key.
    public var episodeIds: [String] = []
    public var note = ""

    public static let plannedRange = 1 ... 500
    public static let titleLimit = 200
    public static let noteLimit = 4000

    public init(editing: TreatmentSeriesDTO? = nil, today: Date = .now, calendar: Calendar = .current) {
        startsOn = calendar.startOfDay(for: today)
        guard let series = editing else { return }
        title = series.title ?? ""
        kind = series.kind ?? "THERAPY"
        plannedSessions = series.plannedSessions
        startsOn = series.startsOn.flatMap { Self.date($0, calendar: calendar) } ?? startsOn
        validUntil = series.validUntil.flatMap { Self.date($0, calendar: calendar) }
        prescriberId = series.prescriber?.id
        performerId = series.performer?.id
        episodeId = series.condition?.id
        episodeIds = series.conditions.map(\.id)
        note = series.note ?? ""
    }

    public var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isValid: Bool {
        !trimmedTitle.isEmpty && trimmedTitle.count <= Self.titleLimit && note.count <= Self.noteLimit
            && plannedSessions.map(Self.plannedRange.contains) ?? true
    }

    /// Adds `id` to the set, or takes it out; a new one goes last, the order
    /// the server keeps. The server caps the set at 100.
    public mutating func toggleCondition(_ id: String) {
        if let index = episodeIds.firstIndex(of: id) {
            episodeIds.remove(at: index)
        } else if episodeIds.count < Self.conditionLimit {
            episodeIds.append(id)
        }
    }

    public static let conditionLimit = 100

    /// `POST /api/treatment-series`. `multipleConditions` is whether the
    /// server names `care.treatment-series-conditions`: then the set goes as
    /// `episodeIds`, else the one condition as `episodeId`, never both.
    public func createBody(calendar: Calendar = .current, multipleConditions: Bool = false) -> TreatmentSeriesWrite {
        var body = TreatmentSeriesWrite()
        body.title = .set(trimmedTitle)
        body.kind = .set(kind)
        body.plannedSessions = plannedSessions.map { .set($0) } ?? .clear
        body.startsOn = .set(Self.dayKey(startsOn, calendar: calendar))
        if let validUntil { body.validUntil = .set(Self.dayKey(validUntil, calendar: calendar)) }
        if let prescriberId { body.prescriberId = .set(prescriberId) }
        if let performerId { body.performerId = .set(performerId) }
        if multipleConditions {
            if !episodeIds.isEmpty { body.episodeIds = .set(episodeIds) }
        } else if let episodeId {
            body.episodeId = .set(episodeId)
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty { body.note = .set(trimmedNote) }
        return body
    }

    /// `PATCH /api/treatment-series/{id}`: the fields that differ from
    /// `original`. An unchanged condition set sends neither condition key.
    public func patch(
        against original: TreatmentSeriesDTO,
        calendar: Calendar = .current,
        multipleConditions: Bool = false
    ) -> TreatmentSeriesWrite {
        let before = TreatmentSeriesDraft(editing: original, calendar: calendar)
        var body = TreatmentSeriesWrite()
        if trimmedTitle != before.trimmedTitle { body.title = .set(trimmedTitle) }
        if kind != before.kind { body.kind = .set(kind) }
        if plannedSessions != before.plannedSessions { body.plannedSessions = Self.field(plannedSessions) }
        let startKey = Self.dayKey(startsOn, calendar: calendar)
        if startKey != Self.dayKey(before.startsOn, calendar: calendar) { body.startsOn = .set(startKey) }
        let untilKey = validUntil.map { Self.dayKey($0, calendar: calendar) }
        if untilKey != before.validUntil.map({ Self.dayKey($0, calendar: calendar) }) { body.validUntil = Self.field(untilKey) }
        if prescriberId != before.prescriberId { body.prescriberId = Self.field(prescriberId) }
        if performerId != before.performerId { body.performerId = Self.field(performerId) }
        if multipleConditions {
            if episodeIds != before.episodeIds { body.episodeIds = .set(episodeIds) }
        } else if episodeId != before.episodeId {
            body.episodeId = Self.field(episodeId)
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedNote != before.note.trimmingCharacters(in: .whitespacesAndNewlines) {
            body.note = Self.field(trimmedNote.isEmpty ? nil : trimmedNote)
        }
        return body
    }

    /// End the series today (`endedOn`), or reopen it (`null`).
    public static func endBody(ended: Bool, today: Date = .now, calendar: Calendar = .current) -> TreatmentSeriesWrite {
        var body = TreatmentSeriesWrite()
        body.endedOn = ended ? .set(dayKey(today, calendar: calendar)) : .clear
        return body
    }

    // MARK: - Day keys

    /// `YYYY-MM-DD` of `date` in `calendar` (the day the person picked).
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Midnight of a `YYYY-MM-DD` key in `calendar`; `nil` for an unreadable key.
    public static func date(_ key: String, calendar: Calendar = .current) -> Date? {
        guard let parts = ReportWindow.dayComponents(key) else { return nil }
        return calendar.date(from: parts)
    }

    private static func field<T>(_ value: T?) -> RecordPatchField<T> {
        value.map { .set($0) } ?? .clear
    }
}

/// The session form (#195): when, how it went, and which series it
/// belongs to. A new visit sends what the form holds; an edit sends what
/// changed, and choosing no series sends `seriesId: null`.
public struct SeriesVisitDraft: Equatable, Sendable {
    /// The statuses a visit can have, in the web's order.
    public static let statuses = ["PLANNED", "DONE", "CANCELLED", "NO_SHOW"]

    public var occurredAt: Date
    public var status: String
    public var seriesId: String?

    /// A new session: booked when it lies ahead, done otherwise.
    public init(newIn seriesId: String?, at date: Date = .now, now: Date = .now) {
        occurredAt = date
        status = date > now ? "PLANNED" : "DONE"
        self.seriesId = seriesId
    }

    public init(editing visit: EncounterDTO) {
        occurredAt = visit.occurredAt
        status = visit.status ?? "DONE"
        seriesId = visit.series?.id
    }

    public func createBody(kind: String?) -> SeriesVisitCreate {
        SeriesVisitCreate(occurredAt: occurredAt, status: status, kind: kind, seriesId: seriesId)
    }

    public func patch(against visit: EncounterDTO) -> SeriesVisitUpdate {
        let before = SeriesVisitDraft(editing: visit)
        var body = SeriesVisitUpdate()
        if occurredAt != before.occurredAt { body.occurredAt = .set(occurredAt) }
        if status != before.status { body.status = .set(status) }
        if seriesId != before.seriesId { body.seriesId = seriesId.map { .set($0) } ?? .clear }
        return body
    }
}
