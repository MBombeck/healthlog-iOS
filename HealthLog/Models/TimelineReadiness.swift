import Foundation

/// `GET /api/timeline/readiness` (server 1.42): what each lane already
/// carries and, for a lane with a gap, the one place that would fill it. The
/// status is the server's; the app only words it.
public struct TimelineReadiness: Decodable, Sendable, Equatable {
    /// One lane with its gaps.
    public struct Lane: Decodable, Sendable, Equatable {
        public let key: String
        public let status: String
        public let gaps: [String]

        private enum CodingKeys: String, CodingKey { case key, status, gaps }

        public init(key: String, status: String, gaps: [String]) {
            self.key = key
            self.status = status
            self.gaps = gaps
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            status = try c.decode(String.self, forKey: .status)
            gaps = ((try? c.decodeIfPresent([Lenient<GapKey>].self, forKey: .gaps)) ?? []).compactMap(\.value?.key)
        }

        private struct GapKey: Decodable {
            let key: String
        }
    }

    public let lanes: [Lane]

    private enum CodingKeys: String, CodingKey { case lanes }

    public init(lanes: [Lane]) {
        self.lanes = lanes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lanes = ((try? c.decodeIfPresent([Lenient<Lane>].self, forKey: .lanes)) ?? []).compactMap(\.value)
    }
}
