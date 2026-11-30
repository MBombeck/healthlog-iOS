import Foundation

/// **M1 (Bughunt 3) — source-priority keys this build does not model
/// travel back untouched.**
///
/// `PUT /api/auth/me/source-priority` REPLACES the stored JSON
/// (`route.ts`, `data: { sourcePriorityJson: parsed.data }`), and the server
/// knows more ladders than the DTO names (24 metric keys in
/// `SOURCE_PRIORITY_METRIC_KEYS`, more to come). A synthesised decoder dropped
/// every key it had no property for, so the first ladder change from the
/// iPhone erased the web's order for `stress`, `hrvRmssd`, `bodyBattery` and
/// the rest. Both levels (flat W5e keys and the nested `metricPriority`) now
/// keep what they do not know as raw JSON and write it back verbatim.
public indirect enum SourcePriorityJSON: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([SourcePriorityJSON])
    case object([String: SourcePriorityJSON])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(Double.self) {
            self = .number(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else if let value = try? c.decode([SourcePriorityJSON].self) {
            self = .array(value)
        } else {
            self = try .object(c.decode([String: SourcePriorityJSON].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .string(value): try c.encode(value)
        case let .number(value): try c.encode(value)
        case let .bool(value): try c.encode(value)
        case let .array(value): try c.encode(value)
        case let .object(value): try c.encode(value)
        case .null: try c.encodeNil()
        }
    }

    /// A ladder as JSON, for a key the DTO has no property for.
    static func ladder(_ sources: [String]) -> SourcePriorityJSON {
        .array(sources.map(SourcePriorityJSON.string))
    }

    /// The ladder this value holds, or `nil` when it is not a list of strings.
    var ladder: [String]? {
        guard case let .array(items) = self else { return nil }
        let strings = items.compactMap { item -> String? in
            if case let .string(value) = item { return value }
            return nil
        }
        return strings.count == items.count ? strings : nil
    }
}

/// A coding key for any JSON object key.
struct SourcePriorityAnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue _: Int) {
        nil
    }
}

extension SourcePriorityJSON {
    /// Every key of `decoder`'s object that is not in `known`, as raw JSON.
    static func unknownKeys(in decoder: Decoder, known: Set<String>) throws -> [String: SourcePriorityJSON] {
        let c = try decoder.container(keyedBy: SourcePriorityAnyKey.self)
        var out: [String: SourcePriorityJSON] = [:]
        for key in c.allKeys where !known.contains(key.stringValue) {
            out[key.stringValue] = try c.decode(SourcePriorityJSON.self, forKey: key)
        }
        return out
    }

    /// Write `values` into `encoder`'s object beside the known keys.
    static func encode(_ values: [String: SourcePriorityJSON], to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: SourcePriorityAnyKey.self)
        for (key, value) in values {
            try c.encode(value, forKey: SourcePriorityAnyKey(stringValue: key))
        }
    }
}
