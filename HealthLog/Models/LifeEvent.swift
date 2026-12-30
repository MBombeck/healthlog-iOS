import Foundation

/// What a life event is about (`LifeEventCategory`).
public enum LifeEventCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case family = "FAMILY"
    case home = "HOME"
    case work = "WORK"
    case loss = "LOSS"
    case other = "OTHER"

    public var id: String {
        rawValue
    }

    /// The web's `lifeEvents.category.*` wording.
    public var label: String {
        switch self {
        case .family: String(localized: "lifeEvents.category.FAMILY")
        case .home: String(localized: "lifeEvents.category.HOME")
        case .work: String(localized: "lifeEvents.category.WORK")
        case .loss: String(localized: "lifeEvents.category.LOSS")
        case .other: String(localized: "lifeEvents.category.OTHER")
        }
    }
}

/// How exactly a life event is dated (`LifeEventPrecision`). It holds for
/// both ends: at a month the date is its first day, at a year the first of
/// January.
public enum LifeEventPrecision: String, CaseIterable, Codable, Sendable, Identifiable {
    case day = "DAY"
    case month = "MONTH"
    case year = "YEAR"

    public var id: String {
        rawValue
    }

    /// `key` moved to the first day of its month or year, the one spelling
    /// the server accepts.
    public func aligned(_ key: String) -> String {
        guard TimelineDay.number(key) != nil else { return key }
        return switch self {
        case .day: key
        case .month: "\(key.prefix(7))-01"
        case .year: "\(key.prefix(4))-01-01"
        }
    }
}

/// One life event (`GET /api/life-events`, server 1.42). Title and note are
/// the person's most private words: they stay in memory, never in a cache or
/// a log. A category this build does not know reads as none, so an edit asks
/// for one instead of changing it silently.
public struct LifeEvent: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let category: LifeEventCategory?
    /// Calendar days, `YYYY-MM-DD`, aligned to ``precision``.
    public let startDate: String
    public let endDate: String?
    public let precision: LifeEventPrecision
    /// `nil` when the server could not read the stored title.
    public let title: String?
    public let note: String?

    public init(
        id: String,
        category: LifeEventCategory?,
        startDate: String,
        endDate: String? = nil,
        precision: LifeEventPrecision = .day,
        title: String?,
        note: String? = nil
    ) {
        self.id = id
        self.category = category
        self.startDate = startDate
        self.endDate = endDate
        self.precision = precision
        self.title = title
        self.note = note
    }

    private enum CodingKeys: String, CodingKey { case id, category, startDate, endDate, precision, title, note }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        category = try? c.decodeIfPresent(LifeEventCategory.self, forKey: .category)
        startDate = try c.decode(String.self, forKey: .startDate)
        endDate = try? c.decodeIfPresent(String.self, forKey: .endDate)
        precision = try c.decode(LifeEventPrecision.self, forKey: .precision)
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        note = try? c.decodeIfPresent(String.self, forKey: .note)
    }
}

/// `{ events: [...] }`; a row the app cannot read is left out on its own.
struct LifeEventList: Decodable, Sendable {
    let events: [LifeEvent]

    private enum CodingKeys: String, CodingKey { case events }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        events = try c.decode([Lenient<LifeEvent>].self, forKey: .events).compactMap(\.value)
    }
}

/// The body of a create (every required field set) or of an edit (only what
/// changed). `null` clears the end or the note.
public struct LifeEventWrite: Encodable, Sendable, Equatable {
    public var category: LifeEventCategory?
    public var precision: LifeEventPrecision?
    public var startDate: String?
    public var endDate: RecordPatchField<String> = .unchanged
    public var title: String?
    public var note: RecordPatchField<String> = .unchanged

    public init() {}

    /// Nothing to send; the server refuses an empty edit.
    public var isEmpty: Bool {
        self == LifeEventWrite()
    }

    private enum CodingKeys: String, CodingKey { case category, precision, startDate, endDate, title, note }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(category, forKey: .category)
        try c.encodeIfPresent(precision, forKey: .precision)
        try c.encodeIfPresent(startDate, forKey: .startDate)
        try endDate.encode(into: &c, forKey: .endDate)
        try c.encodeIfPresent(title, forKey: .title)
        try note.encode(into: &c, forKey: .note)
    }
}

/// What the life-event form edits, with the server's own rules
/// (`lifeEventCreateSchema`): a title, a kind and a start; an end not before
/// the start.
struct LifeEventDraft: Equatable {
    static let titleLimit = 120
    static let noteLimit = 2000

    /// The years on offer: from 1900 to a few ahead, for what is planned.
    static let firstYear = 1900

    static func lastYear(today: String = TimelineDay.key(of: .now)) -> Int {
        (Int(today.prefix(4)) ?? 2026) + 5
    }

    /// Newest first; a stored year outside the range stays choosable.
    static func years(including year: Int, today: String = TimelineDay.key(of: .now)) -> [Int] {
        let range = firstYear ... lastYear(today: today)
        return (Array(range) + (range.contains(year) ? [] : [year])).sorted(by: >)
    }

    var title: String
    var category: LifeEventCategory?
    private(set) var precision: LifeEventPrecision
    private(set) var start: String
    /// `nil` for a moment, a day for a period.
    private(set) var end: String?
    var note: String

    /// A new event on `day` (`YYYY-MM-DD`).
    init(day: String) {
        title = ""
        category = nil
        precision = .day
        start = day
        end = nil
        note = ""
    }

    init(_ event: LifeEvent) {
        title = event.title ?? ""
        category = event.category
        precision = event.precision
        start = event.startDate
        end = event.endDate
        note = event.note ?? ""
    }

    /// Another precision moves both ends to its first day.
    mutating func setPrecision(_ next: LifeEventPrecision) {
        precision = next
        start = next.aligned(start)
        end = end.map(next.aligned)
    }

    mutating func setStart(_ key: String) {
        start = precision.aligned(key)
    }

    mutating func setEnd(_ key: String?) {
        end = key.map(precision.aligned)
    }

    var endsBeforeStart: Bool {
        end.map { $0 < start } ?? false
    }

    var canSave: Bool {
        !trimmedTitle.isEmpty && category != nil && !endsBeforeStart
    }

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedNote: String? {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// The `POST` body, `nil` while the form is not complete.
    func createBody() -> LifeEventWrite? {
        guard canSave, let category else { return nil }
        var body = LifeEventWrite()
        body.category = category
        body.precision = precision
        body.startDate = start
        if let end { body.endDate = .set(end) }
        body.title = trimmedTitle
        if let trimmedNote { body.note = .set(trimmedNote) }
        return body
    }

    /// The `PATCH` body. Precision and both dates travel together when one of
    /// them moved, because the server checks them against each other.
    func patch(for event: LifeEvent) -> LifeEventWrite? {
        guard canSave else { return nil }
        var body = LifeEventWrite()
        if trimmedTitle != event.title { body.title = trimmedTitle }
        if category != event.category { body.category = category }
        if trimmedNote != event.note { body.note = trimmedNote.map { .set($0) } ?? .clear }
        if precision != event.precision || start != event.startDate || end != event.endDate {
            body.precision = precision
            body.startDate = start
            body.endDate = end.map { .set($0) } ?? .clear
        }
        return body
    }
}
