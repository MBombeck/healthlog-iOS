import Foundation

/// `replaces` (server 1.51.0): what this very device knows to be stored. The
/// server takes something away only from a device that names what stands there;
/// a phone that knows only a part (new, restored from a backup, still filling
/// up) says ``unknown`` and changes nothing.
///
/// On the wire one value, a list of up to ``limit`` after an answer got lost,
/// or an explicit `null`. The absent field is another answer ("a client that
/// does not know the rule", the last write wins) and is a `nil` property at the
/// call site. A stored entry read back turns `null` into absent, so whoever
/// sends a kept entry states it again.
public enum Replaces<Value: Codable & Sendable & Equatable>: Codable, Sendable, Equatable {
    /// Any one of these may be stored. Never empty: see ``init(_:)``.
    case known([Value])
    case unknown

    /// The server takes at most four.
    public static var limit: Int {
        4
    }

    public init(_ values: [Value]) {
        self = values.isEmpty ? .unknown : .known(values)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .unknown
        } else if let list = try? container.decode([Value].self) {
            self.init(list)
        } else {
            self = try .known([container.decode(Value.self)])
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .unknown: try container.encodeNil()
        case let .known(values) where values.count == 1: try container.encode(values[0])
        case let .known(values): try container.encode(values)
        }
    }
}

/// On a day total: the totals this device sent for the day.
public typealias DayTotalReplaces = Replaces<Double>
