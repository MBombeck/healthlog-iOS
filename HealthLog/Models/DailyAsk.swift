import Foundation

/// One row of the ask card at the top of Home: wire form of `DailyAsk` on
/// `GET /api/daily/digest` (server 1.50.0, #203, server PR #1622).
///
/// The server decides which rows there are, in which order, and when a
/// "later" holds (`resolveDailyAsks`). The app shows them as delivered: it
/// never sorts, folds or adds a row. Gated on ``ServerFeatureKey/dailyAsks``.
///
/// Tolerant like the digest around it: `kind` and `tier` stay raw strings, so
/// a kind this build does not know still decodes and shows without a symbol.
/// A row without an `itemKey` or without a title has no identity and nothing
/// to ask, so it fails to decode and the lossy array skips it.
public struct DailyAsk: Codable, Sendable, Equatable, Identifiable {
    /// What is asked, raw (``kindToken`` maps it).
    public let kind: String
    /// Why it is asked, raw: `safety`, `decision` or `due`.
    public let tier: String
    /// Stable identity, namespaced `<kind>:...`.
    public let itemKey: String
    /// The headline, worded on the server in the response language.
    public let title: String
    /// One sentence, or `nil`.
    public let body: String?
    /// The name of what is asked about (a dose's medication), or `nil`.
    public let subject: String?
    /// Exactly two by contract; the first is the primary one.
    public let actions: [DailyPriorityItem.Action]
    /// A link at the end of the sentence, or `nil`.
    public let learnMore: LearnMore?

    public var id: String {
        itemKey
    }

    public struct LearnMore: Codable, Sendable, Equatable {
        public let labelKey: String
        public let href: String

        public init(labelKey: String, href: String) {
            self.labelKey = labelKey
            self.href = href
        }
    }

    public init(
        kind: String,
        tier: String,
        itemKey: String,
        title: String,
        body: String?,
        subject: String? = nil,
        actions: [DailyPriorityItem.Action],
        learnMore: LearnMore? = nil
    ) {
        self.kind = kind
        self.tier = tier
        self.itemKey = itemKey
        self.title = title
        self.body = body
        self.subject = subject
        self.actions = actions
        self.learnMore = learnMore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        tier = try c.decodeIfPresent(String.self, forKey: .tier) ?? ""
        itemKey = try c.decode(String.self, forKey: .itemKey)
        title = try c.decode(String.self, forKey: .title)
        guard !itemKey.isEmpty, !title.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .itemKey, in: c, debugDescription: "An ask needs a key and a title")
        }
        body = (try? c.decodeIfPresent(String.self, forKey: .body)).flatMap { $0.isEmpty ? nil : $0 }
        subject = (try? c.decodeIfPresent(String.self, forKey: .subject)).flatMap { $0.isEmpty ? nil : $0 }
        actions = (try? c.decodeLossyArray(DailyPriorityItem.Action.self, forKey: .actions)) ?? []
        learnMore = try? c.decodeIfPresent(LearnMore.self, forKey: .learnMore)
    }

    /// The closed kinds of the contract; `nil` for one this build does not know.
    public enum Kind: String, CaseIterable, Sendable {
        case doseWindow = "dose_window"
        case coachCheckin = "coach_checkin"
        case preventiveCare = "preventive_care"
        case upcomingVisit = "upcoming_visit"
        case syncIssue = "sync_issue"
        case pushRelay = "push_relay"
        case serverSetup = "server_setup"
        /// Server 1.50, behind its own features key (#203): the
        /// emergency card is ready for Apple Wallet. "Add" goes the way the
        /// Wallet push goes; "Later" is the day's `ask.later`.
        case emergencyWallet = "emergency_wallet"
    }

    public var kindToken: Kind? {
        Kind(rawValue: kind)
    }

    /// The primary action, shown filled at the trailing edge.
    public var primaryAction: DailyPriorityItem.Action? {
        actions.first
    }

    /// The second action, shown beside it at the leading edge.
    public var secondaryAction: DailyPriorityItem.Action? {
        actions.count > 1 ? actions[1] : nil
    }
}

public extension DailyMorning {
    /// `scores` on `GET /api/daily/morning` (server 1.50.0, #203): last
    /// night's sleep score and today's readiness for the score row on Home.
    /// A `nil` entry means the record does not produce that score: no tile.
    struct Scores: Decodable, Sendable, Equatable {
        public let sleep: Score?
        public let readiness: Score?

        public init(sleep: Score?, readiness: Score?) {
            self.sleep = sleep
            self.readiness = readiness
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sleep = try? c.decodeIfPresent(Score.self, forKey: .sleep)
            readiness = try? c.decodeIfPresent(Score.self, forKey: .readiness)
        }

        private enum CodingKeys: String, CodingKey {
            case sleep, readiness
        }
    }

    /// One score tile: the ring the morning cards carry, one short line
    /// worded on the server, and where the tile leads on the web.
    struct Score: Decodable, Sendable, Equatable {
        public let ring: Ring
        /// One short line (the time asleep, the heaviest pull on readiness,
        /// when the last value was). Home does not draw it: the score's own
        /// page says all of that.
        public let line: String?
        /// The score's name for a one-line slot, worded by the server.
        /// Additive: `nil` leaves the full glossary name in place.
        public let shortLabel: String?
        public let href: String

        public init(ring: Ring, line: String?, shortLabel: String? = nil, href: String) {
            self.ring = ring
            self.line = line
            self.shortLabel = shortLabel
            self.href = href
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ring = try c.decode(Ring.self, forKey: .ring)
            line = (try? c.decodeIfPresent(String.self, forKey: .line))
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            shortLabel = (try? c.decodeIfPresent(String.self, forKey: .shortLabel))
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            href = (try? c.decodeIfPresent(String.self, forKey: .href)) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case ring, line, shortLabel, href
        }
    }
}
