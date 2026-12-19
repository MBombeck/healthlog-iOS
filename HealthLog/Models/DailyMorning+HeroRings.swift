import Foundation

public extension DailyMorning {
    /// `heroRings` on `GET /api/daily/morning` (server 1.51, #232): the
    /// score row, resolved on the server. The app draws ``shown`` as given
    /// and offers ``choices`` in its picker; it never works either out. Ids
    /// stay raw, so a ring a later server adds still decodes (and is left
    /// out where the app cannot name it).
    struct HeroRings: Decodable, Sendable, Equatable {
        /// The person's whole choice, in order; at least one ring.
        public let chosen: [String]
        /// What the row draws: the chosen rings with a value today, in order.
        public let shown: [String]
        /// What a picker offers: rings with a value, the chosen ones, and
        /// `CYCLE` while the cycle is tracked.
        public let choices: [String]

        public init(chosen: [String], shown: [String], choices: [String]) {
            self.chosen = chosen
            self.shown = shown
            self.choices = choices
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            chosen = DailyMorning.lossy(String.self, from: c, forKey: .chosen)
            shown = try c.decode([Lossy].self, forKey: .shown).compactMap(\.value)
            choices = DailyMorning.lossy(String.self, from: c, forKey: .choices)
        }

        private enum CodingKeys: String, CodingKey {
            case chosen, shown, choices
        }

        private struct Lossy: Decodable {
            let value: String?
            init(from decoder: Decoder) throws {
                value = try? String(from: decoder)
            }
        }

        /// The shown rings this build can name, in order.
        public var shownRings: [HeroRingID] {
            shown.compactMap(HeroRingID.init(rawValue:))
        }

        /// The chosen rings this build can name, in order.
        public var chosenRings: [HeroRingID] {
            chosen.compactMap(HeroRingID.init(rawValue:))
        }

        /// The offered rings this build can name, in the server's order.
        public var choiceRings: [HeroRingID] {
            choices.compactMap(HeroRingID.init(rawValue:))
        }
    }

    /// The facts behind the cycle ring, as the cycle page shows them.
    struct CycleFacts: Decodable, Sendable, Equatable {
        /// 1-based day of the cycle; the number in the ring.
        public let day: Int
        /// `MENSTRUAL`, `FOLLICULAR`, `OVULATORY` or `LUTEAL`, raw; `nil`
        /// while the cycle is still learning.
        public let phase: String?
        /// The forecast's next period start (`YYYY-MM-DD`), or `nil`.
        public let nextStart: String?

        public init(day: Int, phase: String?, nextStart: String?) {
            self.day = day
            self.phase = phase
            self.nextStart = nextStart
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decode(Int.self, forKey: .day)
            phase = try? c.decodeIfPresent(String.self, forKey: .phase)
            nextStart = try? c.decodeIfPresent(String.self, forKey: .nextStart)
        }

        private enum CodingKeys: String, CodingKey {
            case day, phase, nextStart
        }
    }
}
