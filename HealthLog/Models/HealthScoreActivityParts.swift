import Foundation

/// **The activity pillar's two parts** (server 1.51, #228, feature
/// `insights.score-activity-parts`): `value.activityParts` on the ACTIVITY
/// pillar of `GET /api/analytics` (`healthScore.pillars[]`).
///
/// The pillar is the higher of a steps part and an exercise part (WHO 2020:
/// moderate plus twice the vigorous minutes a week against 150 for three
/// quarters, strength days against two for one quarter), the exercise part
/// held to 50 points above the steps part. The number alone cannot say which
/// part it came from; this block does. Read as served, never recomputed.
/// The app shows the parts as the web does: as the two unweighted inputs of
/// "Berechnung" and the pillar's reading in weekly minutes, both served on
/// the score page. The block is decoded so the pillar row reads it safely.
///
/// Absent on every other pillar and on a server before 1.51. Decoding never
/// throws past the top: a part of the wrong shape reads as absent.
public struct HealthScoreActivityParts: Decodable, Sendable, Equatable {
    /// Which part the pillar's score, `observed` and `reference` come from.
    public enum Decider: String, Sendable, Equatable {
        case steps
        case exercise
    }

    public struct Steps: Decodable, Sendable, Equatable {
        public let score: Int
        public let stepsPerDay: Int
        /// The steps a day the part counts as full (10,000, 8,000 from 60).
        public let plateau: Int

        public init(score: Int, stepsPerDay: Int, plateau: Int) {
            self.score = score
            self.stepsPerDay = stepsPerDay
            self.plateau = plateau
        }
    }

    public struct Exercise: Decodable, Sendable, Equatable {
        public let score: Int
        public let aerobicScore: Int
        public let strengthScore: Int
        public let moderateMinPerWeek: Int
        public let vigorousMinPerWeek: Int
        public let strengthDaysPerWeek: Double

        public init(
            score: Int,
            aerobicScore: Int,
            strengthScore: Int,
            moderateMinPerWeek: Int,
            vigorousMinPerWeek: Int,
            strengthDaysPerWeek: Double
        ) {
            self.score = score
            self.aerobicScore = aerobicScore
            self.strengthScore = strengthScore
            self.moderateMinPerWeek = moderateMinPerWeek
            self.vigorousMinPerWeek = vigorousMinPerWeek
            self.strengthDaysPerWeek = strengthDaysPerWeek
        }
    }

    public let decidedBy: Decider
    /// The exercise part was held to the steps part plus 50.
    public let capped: Bool
    /// `nil` when fewer than 21 of the 28 days carry steps.
    public let steps: Steps?
    /// `nil` when no training source covers the window.
    public let exercise: Exercise?

    public init(decidedBy: Decider, capped: Bool, steps: Steps?, exercise: Exercise?) {
        self.decidedBy = decidedBy
        self.capped = capped
        self.steps = steps
        self.exercise = exercise
    }

    private enum CodingKeys: String, CodingKey { case decidedBy, capped, steps, exercise }

    /// An unknown decider throws, so the caller's `try?` drops the block
    /// rather than naming a part the server did not name.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decode(String.self, forKey: .decidedBy)
        guard let decider = Decider(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: .decidedBy, in: c, debugDescription: "Unknown decidedBy: \(raw)")
        }
        decidedBy = decider
        capped = (try? c.decodeIfPresent(Bool.self, forKey: .capped)) ?? false
        steps = try? c.decodeIfPresent(Steps.self, forKey: .steps)
        exercise = try? c.decodeIfPresent(Exercise.self, forKey: .exercise)
    }
}
