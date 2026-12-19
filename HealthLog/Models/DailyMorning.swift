import Foundation

/// Wire-form mirror of `GET /api/daily/morning` (server 1.50.0, #203,
/// server PR #1534): the **morning read** on the start page. OpenAPI
/// `DailyMorning`, `DailyMorningCard`, `DailyMorningRing`, `DeviceSourceValue`.
///
/// One sentence chosen by fixed rules from the day's own readings and up to
/// two cards (last night, what is different today). Data, never model text:
/// the app shows the sentence and every line as the server words them and
/// never bands a score itself. The third card of the morning ("to do today")
/// is built by the app from the digest's rows (the medications fact, the
/// cycle day, ``DailyDigest/worthALook``); the morning carries only its title
/// (``toDo``).
///
/// Gated on ``ServerFeatureKey/dailyMorning``; a server without the key never
/// gets asked. The decode is tolerant like ``DailyDigest``: tokens stay raw
/// strings (an unknown `lead.key` or card `kind` still decodes), and a single
/// malformed card, line or device value is skipped instead of failing the read.
public struct DailyMorning: Decodable, Sendable, Equatable {
    public let lead: Lead
    /// Night first, then what is different today; never padded, at most two.
    public let cards: [Card]
    /// The title of the third card, "to do today", which the app builds
    /// from the digest. `nil` from a server that does not send it yet.
    public let toDo: CardTitle?
    /// The sleep score and readiness for the score row on Home (#203,
    /// server PR #1622). `nil` from a server that does not send them yet.
    public let scores: Scores?
    /// The start page's score row as the server resolved it (server 1.51,
    /// #232, behind ``ServerFeatureKey/dashboardHeroRings``). `nil` from
    /// a server or a cache before it: the row keeps its three rings.
    public let heroRings: HeroRings?
    /// ISO-8601 instant the morning was read (never rendered).
    public let generatedAt: String

    public init(
        lead: Lead,
        cards: [Card],
        toDo: CardTitle? = nil,
        scores: Scores? = nil,
        heroRings: HeroRings? = nil,
        generatedAt: String
    ) {
        self.lead = lead
        self.cards = cards
        self.toDo = toDo
        self.scores = scores
        self.heroRings = heroRings
        self.generatedAt = generatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lead = try c.decode(Lead.self, forKey: .lead)
        cards = Array(Self.lossy(Card.self, from: c, forKey: .cards).prefix(Self.maxCards))
        toDo = try? c.decodeIfPresent(CardTitle.self, forKey: .toDo)
        scores = try? c.decodeIfPresent(Scores.self, forKey: .scores)
        heroRings = try? c.decodeIfPresent(HeroRings.self, forKey: .heroRings)
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case lead, cards, toDo, scores, heroRings, generatedAt
    }

    /// `cards.maxItems` of the contract.
    static let maxCards = 2

    // MARK: Lead

    /// The morning sentence: final, one sentence, no model text.
    public struct Lead: Decodable, Sendable, Equatable {
        /// The rule that chose the sentence, 0 to 10; 0 wins over 1.
        public let rank: Int
        /// The rule by name, raw (``keyToken`` maps it).
        public let key: String
        /// The sentence, shown exactly as delivered.
        public let text: String
        /// The language `text` is in.
        public let language: String

        public init(rank: Int, key: String, text: String, language: String) {
            self.rank = rank
            self.key = key
            self.text = text
            self.language = language
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            rank = (try? c.decodeIfPresent(Int.self, forKey: .rank)) ?? Key.nothing.rank
            key = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? ""
            text = try c.decode(String.self, forKey: .text)
            language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case rank, key, text, language
        }

        /// The closed rule set, or `nil` for a key this build does not know.
        public var keyToken: Key? {
            Key(rawValue: key)
        }

        /// `lead.key`, ranks 0 to 10 in this order.
        public enum Key: String, CaseIterable, Sendable {
            case floor
            case restMode = "rest_mode"
            case coincident
            case vitalOutside = "vital_outside"
            case sleepPending = "sleep_pending"
            case sourceQuiet = "source_quiet"
            case readiness
            case nightNotable = "night_notable"
            case inRange = "in_range"
            case planned
            case nothing

            /// The rank the server gives the rule.
            public var rank: Int {
                Self.allCases.firstIndex(of: self) ?? 10
            }
        }
    }

    // MARK: Card title

    /// A card's name as the server words it in the request's language
    /// (`Accept-Language`), with the glossary key it stands for. Both are
    /// optional: a server before the field, or an empty `title`, leaves the
    /// app's own name in place (``title`` is then `nil`).
    public struct CardTitle: Decodable, Sendable, Equatable {
        /// `daily.morningCard.title.night`, `.todayDifferent` or `.toDo`, raw.
        public let titleKey: String?
        /// The name, shown exactly as delivered; never empty.
        public let title: String?

        public init(titleKey: String?, title: String?) {
            self.titleKey = titleKey
            self.title = title.flatMap { $0.isEmpty ? nil : $0 }
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                titleKey: try? c.decodeIfPresent(String.self, forKey: .titleKey),
                title: try? c.decodeIfPresent(String.self, forKey: .title)
            )
        }

        private enum CodingKeys: String, CodingKey {
            case titleKey, title
        }
    }

    // MARK: Card

    public struct Card: Decodable, Sendable, Equatable {
        /// `night` or `today_different`, raw (``kindToken`` maps it).
        public let kind: String
        /// The card's name from the server, `nil` when it sent none.
        public let heading: CardTitle?
        /// The score ring; `nil` when the card shows values instead.
        public let ring: Ring?
        /// Up to three short lines, worded on the server.
        public let lines: [Line]
        /// Device scores under the vendor's name and scale, no band.
        public let sourceValues: [SourceValue]
        /// Where the card leads on the web.
        public let href: String

        public init(
            kind: String,
            heading: CardTitle? = nil,
            ring: Ring?,
            lines: [Line],
            sourceValues: [SourceValue],
            href: String
        ) {
            self.kind = kind
            self.heading = heading
            self.ring = ring
            self.lines = lines
            self.sourceValues = sourceValues
            self.href = href
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            // `titleKey` and `title` sit on the card itself.
            heading = (try? CardTitle(from: decoder)).flatMap { $0.title == nil && $0.titleKey == nil ? nil : $0 }
            ring = try? c.decodeIfPresent(Ring.self, forKey: .ring)
            lines = Array(DailyMorning.lossy(Line.self, from: c, forKey: .lines).prefix(Self.maxLines))
            sourceValues = DailyMorning.lossy(SourceValue.self, from: c, forKey: .sourceValues)
            href = (try? c.decodeIfPresent(String.self, forKey: .href)) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case kind, ring, lines, sourceValues, href
        }

        /// `lines.maxItems` of the contract.
        static let maxLines = 3

        public var kindToken: Kind? {
            Kind(rawValue: kind)
        }

        public enum Kind: String, CaseIterable, Sendable {
            case night
            case todayDifferent = "today_different"
        }
    }

    /// The card's score ring. `score` and `band` are `nil` when the value is
    /// not fresh, `band` also in Rest mode. The app never bands a score.
    public struct Ring: Decodable, Sendable, Equatable {
        public let score: Int?
        /// `green`, `yellow` or `red`, raw.
        public let band: String?
        public let fresh: Bool
        /// The local day (`YYYY-MM-DD`) the value rests on.
        public let asOfDay: String?

        public init(score: Int?, band: String?, fresh: Bool, asOfDay: String?) {
            self.score = score
            self.band = band
            self.fresh = fresh
            self.asOfDay = asOfDay
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A value off the contract (a fraction) still reads as a whole score.
            score = (try? c.decodeIfPresent(Double.self, forKey: .score)).flatMap { Int(exactly: $0.rounded()) }
            band = try? c.decodeIfPresent(String.self, forKey: .band)
            fresh = (try? c.decodeIfPresent(Bool.self, forKey: .fresh)) ?? false
            asOfDay = try? c.decodeIfPresent(String.self, forKey: .asOfDay)
        }

        private enum CodingKeys: String, CodingKey {
            case score, band, fresh, asOfDay
        }

        /// The number the ring may show: only a fresh score has one.
        public var shownScore: Int? {
            fresh ? score : nil
        }

        /// The band the ring may carry: only a fresh score has one.
        public var shownBand: String? {
            fresh ? band : nil
        }
    }

    public struct Line: Decodable, Sendable, Equatable {
        public let text: String
        public let href: String?

        public init(text: String, href: String?) {
            self.text = text
            self.href = href
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            text = try c.decode(String.self, forKey: .text)
            href = try? c.decodeIfPresent(String.self, forKey: .href)
        }

        private enum CodingKeys: String, CodingKey {
            case text, href
        }
    }

    /// A score a device computed, under the vendor's own name and scale
    /// (Polar Nightly Recharge on 1 to 6). It carries no band by design.
    public struct SourceValue: Decodable, Sendable, Equatable {
        /// The row's `MeasurementSource` (`WHOOP`, `OURA`, `POLAR`, ...).
        public let source: String
        /// The vendor's name for the score, resolved on the server.
        public let label: String
        public let value: Double
        /// The top of the vendor's scale: 100, or 6 for Polar.
        public let scaleMax: Double
        public let measuredAt: String

        public init(source: String, label: String, value: Double, scaleMax: Double, measuredAt: String) {
            self.source = source
            self.label = label
            self.value = value
            self.scaleMax = scaleMax
            self.measuredAt = measuredAt
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? ""
            label = try c.decode(String.self, forKey: .label)
            value = try c.decode(Double.self, forKey: .value)
            scaleMax = try c.decode(Double.self, forKey: .scaleMax)
            measuredAt = (try? c.decodeIfPresent(String.self, forKey: .measuredAt)) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case source, label, value, scaleMax, measuredAt
        }
    }

    // MARK: Lossy arrays

    /// The elements of an array that decode; a malformed one is skipped, an
    /// absent or null array is empty.
    static func lossy<T: Decodable, K: CodingKey>(
        _: T.Type,
        from c: KeyedDecodingContainer<K>,
        forKey key: K
    ) -> [T] {
        guard let rows = try? c.decodeIfPresent([Lossy<T>].self, forKey: key) else { return [] }
        return rows.compactMap(\.value)
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?

        init(from decoder: Decoder) throws {
            value = try? T(from: decoder)
        }
    }
}
