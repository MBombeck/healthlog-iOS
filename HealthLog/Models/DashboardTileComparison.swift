import Foundation

/// `tiles.comparison[widgetId]` of `GET /api/dashboard/snapshot` (server
/// 1.50, feature key `dashboard.tile-comparison-bands`): where the two means
/// of a tile's comparison line stand against the person's target range, as
/// the server judged it, and the line that says so. The app draws the band
/// and shows the line; it never places a value in a range itself.
public struct DashboardTileComparison: Codable, Sendable, Hashable {
    /// The band a mean falls in, named as the score rings name theirs.
    public enum Band: String, Codable, Sendable, Hashable, CaseIterable {
        case good, fair, low
    }

    /// Which way a mean lies outside the range.
    public enum Side: String, Codable, Sendable, Hashable, CaseIterable {
        case above, below
    }

    /// One mean's verdict. Both fields are `nil` where the server has none,
    /// and a token this build cannot read is `nil` on its own.
    public struct Verdict: Codable, Sendable, Hashable {
        public let band: Band?
        public let side: Side?

        public init(band: Band? = nil, side: Side? = nil) {
            self.band = band
            self.side = side
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            band = try? c.decodeIfPresent(Band.self, forKey: .band)
            side = try? c.decodeIfPresent(Side.self, forKey: .side)
        }

        private enum CodingKeys: String, CodingKey {
            case band, side
        }
    }

    public let avg7: Verdict?
    public let avg30: Verdict?
    /// The deviation in the server's own words, in the answer's language
    /// ("Über dem Zielbereich"); `nil` where the tile has nothing to say.
    /// Shown as it comes.
    public let line: String?

    public init(avg7: Verdict? = nil, avg30: Verdict? = nil, line: String? = nil) {
        self.avg7 = avg7
        self.avg30 = avg30
        self.line = line
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        avg7 = try? c.decodeIfPresent(Verdict.self, forKey: .avg7)
        avg30 = try? c.decodeIfPresent(Verdict.self, forKey: .avg30)
        line = try? c.decodeIfPresent(String.self, forKey: .line)
    }

    private enum CodingKeys: String, CodingKey {
        case avg7, avg30, line
    }

    /// Decodes one entry of the map without failing the map: an entry this
    /// build cannot read is left out.
    struct Lossy: Decodable {
        let value: DashboardTileComparison?

        init(from decoder: Decoder) throws {
            value = try? DashboardTileComparison(from: decoder)
        }
    }
}
