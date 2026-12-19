import Foundation

/// Server 1.50 (#209): on a `reconstructed` night, the order another
/// writer of the same sleep recorded, such as the asleep and awake times the
/// WHOOP app writes to Apple Health for a night WHOOP itself sends only as
/// totals.
///
/// The hypnogram draws these segments in place of the night's own
/// `segments`, over `start` to `end`, and names `source` beside the chart.
/// The night's totals, source and score stay the night's own. `nil` on a
/// measured night (its `segments` are the timeline), when no other writer
/// recorded an order, and from a server before 1.50.
public struct SleepNightTimeline: Codable, Sendable, Equatable {
    /// Wire `MeasurementSource` of the writer whose order this is.
    public let source: String?
    /// Optional device refinement of that writer (`watch`, `phone`, ...).
    public let deviceType: String?
    /// Start of the recorded order (UTC).
    public let start: Date
    /// End of the recorded order (UTC).
    public let end: Date
    /// Awakenings counted in this order. The night's own count is 0 on a
    /// reconstructed night, so the chart reads this one.
    public let awakenings: Int?
    /// The recorded spans, same shape and lossy decode as the night's.
    public let segments: [SleepSegment]

    private enum CodingKeys: String, CodingKey {
        case source, deviceType, start, end, awakenings, segments
    }

    public init(
        source: String?,
        deviceType: String? = nil,
        start: Date,
        end: Date,
        awakenings: Int?,
        segments: [SleepSegment]
    ) {
        self.source = source
        self.deviceType = deviceType
        self.start = start
        self.end = end
        self.awakenings = awakenings
        self.segments = segments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
        deviceType = try? c.decodeIfPresent(String.self, forKey: .deviceType)
        start = try c.decode(Date.self, forKey: .start)
        end = try c.decode(Date.self, forKey: .end)
        awakenings = (try? c.decodeIfPresent(Double.self, forKey: .awakenings)).flatMap { Int(safeServer: $0) }
        let lossy = try c.decodeIfPresent([SleepSession.LossySegment].self, forKey: .segments) ?? []
        segments = lossy.compactMap(\.segment)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(deviceType, forKey: .deviceType)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encodeIfPresent(awakenings, forKey: .awakenings)
        try c.encode(segments, forKey: .segments)
    }
}
