import Foundation

/// The answer of the record-wide search (`POST /api/search`, #289): one
/// list of groups, best group first, each with its hits. The server names the
/// record in its own words and says where it opens (``RecordSearchHit/path``);
/// the app ranks, filters and rewords nothing.
///
/// Decoded leniently: a hit or a group this build cannot read is left out and
/// the rest stays, so a new kind on the server never costs the whole answer.
struct RecordSearchAnswer: Decodable, Equatable, Sendable {
    let groups: [RecordSearchGroup]
    /// The server stopped before it had read every entry; older ones may
    /// match and are not listed.
    let isTruncated: Bool

    init(groups: [RecordSearchGroup], isTruncated: Bool = false) {
        self.groups = groups
        self.isTruncated = isTruncated
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        groups = try c.decode([RecordSearchLossy<RecordSearchGroup>].self, forKey: .groups)
            .compactMap(\.value)
            .filter { !$0.hits.isEmpty }
        isTruncated = (try? c.decode(Bool.self, forKey: .truncated)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case groups, truncated
    }

    /// The answer without the hits whose page a shared record cannot open.
    var forSharedRecord: RecordSearchAnswer {
        RecordSearchAnswer(
            groups: groups.compactMap { group in
                let hits = group.hits.filter { $0.page?.isOwnRecordOnly != true }
                return hits.isEmpty ? nil : RecordSearchGroup(kind: group.kind, hits: hits, hasMore: group.hasMore)
            },
            isTruncated: isTruncated
        )
    }
}

/// The hits of one kind.
struct RecordSearchGroup: Decodable, Equatable, Sendable, Identifiable {
    let kind: RecordSearchKind
    let hits: [RecordSearchHit]
    /// More of this kind matched than the request asked for.
    let hasMore: Bool

    var id: RecordSearchKind {
        kind
    }

    init(kind: RecordSearchKind, hits: [RecordSearchHit], hasMore: Bool = false) {
        self.kind = kind
        self.hits = hits
        self.hasMore = hasMore
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(RecordSearchKind.self, forKey: .kind)
        // A hit without a place to open would be a dead row.
        hits = try c.decode([RecordSearchLossy<RecordSearchHit>].self, forKey: .hits)
            .compactMap(\.value)
            .filter { $0.page != nil }
        hasMore = (try? c.decode(Bool.self, forKey: .more)) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case kind, hits, more
    }
}

/// What a hit is. An open set: the server adds kinds, and one this build has
/// no name for keeps its hits as long as their path leads somewhere here.
struct RecordSearchKind: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    static let visit = RecordSearchKind(rawValue: "visit")
    static let condition = RecordSearchKind(rawValue: "condition")
    static let document = RecordSearchKind(rawValue: "document")
    static let vaccination = RecordSearchKind(rawValue: "vaccination")
    static let lab = RecordSearchKind(rawValue: "lab")
    static let imaging = RecordSearchKind(rawValue: "imaging")
    static let medication = RecordSearchKind(rawValue: "medication")
    static let symptom = RecordSearchKind(rawValue: "symptom")
    static let workout = RecordSearchKind(rawValue: "workout")
    static let note = RecordSearchKind(rawValue: "note")
}

/// One record that matched.
struct RecordSearchHit: Decodable, Equatable, Sendable, Identifiable {
    /// Unique within one answer (`<source>:<record id>`).
    let id: String
    let kind: RecordSearchKind
    /// The record's own name; `nil` when its kind has to name it.
    let title: RecordSearchText?
    /// Short facts beside the name: a practice, a body site, a dose.
    let context: [RecordSearchText]
    /// The part of the record's text the word was found in.
    let snippet: RecordSearchText?
    /// The record's calendar day, `YYYY-MM-DD`.
    let day: String?
    /// The web page that opens the record; ``page`` reads it.
    let path: String
    /// For a note, the entry it was written on (`mood`, `measurement`, `illness`).
    let source: String?

    init(
        id: String,
        kind: RecordSearchKind,
        title: RecordSearchText?,
        context: [RecordSearchText] = [],
        snippet: RecordSearchText? = nil,
        day: String? = nil,
        path: String,
        source: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.context = context
        self.snippet = snippet
        self.day = day
        self.path = path
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(RecordSearchKind.self, forKey: .kind)
        path = try c.decode(String.self, forKey: .path)
        title = try? c.decodeIfPresent(RecordSearchText.self, forKey: .title)
        context = (try? c.decode([RecordSearchLossy<RecordSearchText>].self, forKey: .context))?
            .compactMap(\.value) ?? []
        snippet = try? c.decodeIfPresent(RecordSearchText.self, forKey: .snippet)
        day = try? c.decodeIfPresent(String.self, forKey: .day)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, context, snippet, day, path, source
    }
}

/// Text with the places a search word matched. The server counts them the way
/// JavaScript counts a string, in UTF-16 units, half open.
struct RecordSearchText: Decodable, Equatable, Sendable {
    let text: String
    let marks: [Range<Int>]

    var isMarked: Bool {
        !marks.isEmpty
    }

    init(text: String, marks: [Range<Int>] = []) {
        self.text = text
        let length = text.utf16.count
        // A range past the end, or one that is empty, marks nothing.
        self.marks = marks.filter { !$0.isEmpty && $0.lowerBound >= 0 && $0.upperBound <= length }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let pairs = (try? c.decode([[Int]].self, forKey: .marks)) ?? []
        try self.init(
            text: c.decode(String.self, forKey: .text),
            marks: pairs.compactMap { $0.count == 2 && $0[0] < $0[1] ? $0[0] ..< $0[1] : nil }
        )
    }

    private enum CodingKeys: String, CodingKey {
        case text, marks
    }

    /// The text with every matched part emphasised. Weight only: colour
    /// belongs to a status.
    var emphasised: AttributedString {
        var result = AttributedString(text)
        for mark in marks {
            let lower = String.Index(utf16Offset: mark.lowerBound, in: text)
            let upper = String.Index(utf16Offset: mark.upperBound, in: text)
            guard let start = AttributedString.Index(lower, within: result),
                  let end = AttributedString.Index(upper, within: result), start < end else { continue }
            result[start ..< end].inlinePresentationIntent = .stronglyEmphasized
        }
        return result
    }

    /// The text from shortly before its first match, so the match stands in
    /// view on a line that is cut at its end. Cut at a word, with "…".
    func startingNearMatch(lead: Int = 12) -> RecordSearchText {
        guard let first = marks.first, first.lowerBound > lead else { return self }
        let match = String.Index(utf16Offset: first.lowerBound, in: text)
        let from = text.index(match, offsetBy: -lead, limitedBy: text.startIndex) ?? text.startIndex
        // The first word that starts behind `from`, never behind the match.
        let gap = text[from ..< match].firstIndex(of: " ")
        let start = gap.map { text.index(after: $0) } ?? match
        let cut = start.utf16Offset(in: text)
        let prefix = "…"
        return RecordSearchText(
            text: prefix + text[start...],
            marks: marks.map { ($0.lowerBound - cut + prefix.utf16.count) ..< ($0.upperBound - cut + prefix.utf16.count) }
        )
    }
}

/// An element that may fail to decode without failing its list.
private struct RecordSearchLossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
