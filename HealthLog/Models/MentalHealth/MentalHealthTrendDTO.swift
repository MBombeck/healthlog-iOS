import Foundation

/// One screener's change against the size studies treat as meaningful
/// (server 1.44, `trends` on `GET /api/mental-health/assessments`,
/// `assessment-trend.ts`). Every number and verdict is the server's; the app
/// only words it. Totals and dates only, never an item answer. The SCI has no
/// published threshold and gets no trend.
public struct MentalHealthTrendDTO: Codable, Sendable, Equatable {
    /// How a change reads against the threshold, in the instrument's own
    /// direction.
    public enum Verdict: String, Codable, Sendable, Equatable {
        case improved
        case worsened
        case withinThreshold = "within_threshold"
    }

    public struct ScorePoint: Codable, Sendable, Equatable {
        public let score: Int
        public let takenAt: String

        public init(score: Int, takenAt: String) {
            self.score = score
            self.takenAt = takenAt
        }
    }

    public let instrument: MentalHealthInstrument
    /// Administrations of this instrument on record.
    public let n: Int
    /// The meaningful-change threshold, in the instrument's reported points.
    public let threshold: Int
    public let first: ScorePoint
    public let previous: ScorePoint?
    public let latest: ScorePoint
    public let changeFromPrevious: Int?
    public let changeFromFirst: Int?
    public let sincePrevious: Verdict?
    public let sinceFirst: Verdict?

    public init(
        instrument: MentalHealthInstrument,
        n: Int,
        threshold: Int,
        first: ScorePoint,
        previous: ScorePoint?,
        latest: ScorePoint,
        changeFromPrevious: Int?,
        changeFromFirst: Int?,
        sincePrevious: Verdict?,
        sinceFirst: Verdict?
    ) {
        self.instrument = instrument
        self.n = n
        self.threshold = threshold
        self.first = first
        self.previous = previous
        self.latest = latest
        self.changeFromPrevious = changeFromPrevious
        self.changeFromFirst = changeFromFirst
        self.sincePrevious = sincePrevious
        self.sinceFirst = sinceFirst
    }

    /// An unknown instrument throws out of `MentalHealthInstrument`, so the
    /// lossy list decoder drops the trend; an unknown verdict reads as none,
    /// which hides that one line rather than the whole trend.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        instrument = try c.decode(MentalHealthInstrument.self, forKey: .instrument)
        n = try c.decodeIfPresent(Int.self, forKey: .n) ?? 0
        threshold = try c.decode(Int.self, forKey: .threshold)
        first = try c.decode(ScorePoint.self, forKey: .first)
        previous = try c.decodeIfPresent(ScorePoint.self, forKey: .previous)
        latest = try c.decode(ScorePoint.self, forKey: .latest)
        changeFromPrevious = try c.decodeIfPresent(Int.self, forKey: .changeFromPrevious)
        changeFromFirst = try c.decodeIfPresent(Int.self, forKey: .changeFromFirst)
        sincePrevious = (try? c.decodeIfPresent(String.self, forKey: .sincePrevious)).flatMap { $0 }.flatMap(Verdict.init(rawValue:))
        sinceFirst = (try? c.decodeIfPresent(String.self, forKey: .sinceFirst)).flatMap { $0 }.flatMap(Verdict.init(rawValue:))
    }
}

/// What the unfiltered history read leaves behind: the rows and the server's
/// trends of the same answer. This is what the `.mentalHealthHistory` cache
/// row holds since the trends came in.
///
/// **Update path.** Older builds cached the bare row array. Such a row still
/// decodes here, as the rows without trends, so the first start after the
/// update paints the history from disk as before and the result simply shows
/// no change line until the next read.
public struct MentalHealthHistorySnapshot: Codable, Sendable, Equatable {
    public let assessments: [MentalHealthAssessmentDTO]
    public let trends: [MentalHealthTrendDTO]

    public init(assessments: [MentalHealthAssessmentDTO], trends: [MentalHealthTrendDTO] = []) {
        self.assessments = assessments
        self.trends = trends
    }

    public init(from decoder: Decoder) throws {
        if let legacy = try? decoder.singleValueContainer().decode([LossyElement<MentalHealthAssessmentDTO>].self) {
            assessments = legacy.compactMap(\.value)
            trends = []
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        assessments = try (c.decodeIfPresent([LossyElement<MentalHealthAssessmentDTO>].self, forKey: .assessments) ?? [])
            .compactMap(\.value)
        trends = (try? c.decodeIfPresent([LossyElement<MentalHealthTrendDTO>].self, forKey: .trends))?.compactMap(\.value) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case assessments, trends
    }
}

/// Decodes one list element, yielding `nil` instead of throwing, so one row
/// this client cannot read drops out without taking the list with it.
struct LossyElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}
