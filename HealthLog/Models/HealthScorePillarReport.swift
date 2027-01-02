import Foundation

/// **The health score's pillars as `GET /api/analytics` reports them**
/// (`healthScore.pillars`, the server's `HealthScoreReport`).
///
/// The snapshot score (``HealthScore``) names the pillars that counted but
/// carries no value per pillar and no reason for a pillar that did not count.
/// The web's Health score panel reads this report for both: a scored pillar
/// gets a row with its value, and a pillar the server withheld for safety
/// signposting (PHQ-9 item 9) is named with the safety line instead of a
/// number. Only those fields are decoded; the report's other blocks stay on
/// the server.
///
/// Every field is optional or tolerant: a pillar row that does not decode is
/// dropped, never the whole report, and an absent report means the surfaces
/// show what the snapshot alone carries, as before.
public struct HealthScorePillarReport: Decodable, Sendable, Equatable {
    public struct Pillar: Decodable, Sendable, Equatable {
        public let id: HealthScorePillar
        /// The server's 0 to 100 pillar score, `nil` when the pillar did not count.
        public let score: Double?
        /// Why the pillar did not count (`insufficient` arm), `nil` on `ok`.
        /// The machine code (`crisis_signposting`, `read_failed`, …).
        public let reason: String?
        /// The server's name of the pillar in the reader's language (the
        /// snapshot's `label`), `nil` from `/api/analytics`.
        public let label: String?
        /// The server's worded reason (the snapshot's `reason`), `nil` from
        /// `/api/analytics`.
        public let reasonText: String?
        /// The pillar's share of the score, 0 to 1, as the server published
        /// it (the snapshot's `weight`, else the composite's `weights` on
        /// `/api/analytics`). `nil` for a pillar that did not count and on a
        /// server that sends none; never worked out here.
        public var weight: Double?
        /// The pillar's own band as the server resolved it (`green`,
        /// `yellow`, `red`; HealthLog#1629): `value.band` on `/api/analytics`,
        /// `band` on the snapshot's row. `nil` for a pillar that did not
        /// count and on a server that sends none; the ring is then neutral.
        public let band: String?
        /// The activity pillar's steps and exercise parts (server 1.51, dev
        /// #228, `value.activityParts`); `nil` on every other pillar, on an
        /// older server and on a snapshot row.
        public let activityParts: HealthScoreActivityParts?

        public init(
            id: HealthScorePillar,
            score: Double?,
            reason: String?,
            label: String? = nil,
            reasonText: String? = nil,
            weight: Double? = nil,
            band: String? = nil,
            activityParts: HealthScoreActivityParts? = nil
        ) {
            self.id = id
            self.score = score
            self.reason = reason
            self.label = label
            self.reasonText = reasonText
            self.weight = weight
            self.band = band
            self.activityParts = activityParts
        }

        private enum CodingKeys: String, CodingKey { case id, result }
        private enum ResultKeys: String, CodingKey { case status, value, reason }
        private enum ValueKeys: String, CodingKey { case score, band, activityParts }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try HealthScorePillar(rawValue: c.decode(String.self, forKey: .id))
            let result = try c.nestedContainer(keyedBy: ResultKeys.self, forKey: .result)
            let status = try result.decode(String.self, forKey: .status)
            if status == "ok" {
                let value = try? result.nestedContainer(keyedBy: ValueKeys.self, forKey: .value)
                score = try value?.decodeIfPresent(Double.self, forKey: .score)
                // A band of another shape is no band, never a lost row.
                band = try? value?.decodeIfPresent(String.self, forKey: .band)
                // Parts this build cannot read are none, never a lost row.
                activityParts = try? value?.decodeIfPresent(HealthScoreActivityParts.self, forKey: .activityParts)
                reason = nil
            } else {
                score = nil
                band = nil
                activityParts = nil
                reason = try result.decodeIfPresent(String.self, forKey: .reason)
            }
            label = nil
            reasonText = nil
            weight = nil
        }
    }

    public let pillars: [Pillar]

    public init(pillars: [Pillar]) {
        self.pillars = pillars
    }

    /// The report from the snapshot's pillar rows (#203). A row with a
    /// value counted; a row without one carries its code and its sentence.
    public init(snapshot rows: [SnapshotScorePillar]) {
        pillars = rows.map { row in
            Pillar(
                id: HealthScorePillar(rawValue: row.id),
                score: row.value,
                reason: row.value == nil ? (row.reasonCode ?? "unavailable") : nil,
                label: row.label.flatMap { $0.isEmpty ? nil : $0 },
                reasonText: row.reason.flatMap { $0.isEmpty ? nil : $0 },
                weight: row.value == nil ? nil : row.weight,
                band: row.value == nil ? nil : row.band
            )
        }
    }

    /// The codes a surface branches on: the safety line and the failed read.
    /// Every other pillar that did not count is shown with the server's
    /// sentence, whatever its code.
    public static let branchedReasons: Set<String> = [crisisReason, "read_failed"]

    private enum CodingKeys: String, CodingKey { case pillars, composite }
    private enum CompositeKeys: String, CodingKey { case value }
    private enum CompositeValueKeys: String, CodingKey { case weights }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try c.decodeIfPresent([Tolerant].self, forKey: .pillars) ?? []
        // `composite.value.weights` (server 1.50): one share per counted
        // pillar. Absent, malformed or on the insufficient arm: no weights.
        let value = try? c.nestedContainer(keyedBy: CompositeKeys.self, forKey: .composite)
            .nestedContainer(keyedBy: CompositeValueKeys.self, forKey: .value)
        let shares = ((try? value?.decodeIfPresent([TolerantWeight].self, forKey: .weights)) ?? [])
            .compactMap(\.share)
        pillars = rows.compactMap(\.pillar).map { pillar in
            guard pillar.score != nil else { return pillar }
            var weighted = pillar
            weighted.weight = shares.first { $0.id == pillar.id }?.weight
            return weighted
        }
    }

    /// One `{ id, weight }` entry that may fail to decode without costing the others.
    private struct TolerantWeight: Decodable {
        let share: (id: HealthScorePillar, weight: Double)?

        private enum Keys: String, CodingKey { case id, weight }

        init(from decoder: Decoder) throws {
            guard let c = try? decoder.container(keyedBy: Keys.self),
                  let id = try? c.decode(String.self, forKey: .id),
                  let weight = try? c.decode(Double.self, forKey: .weight) else
            {
                share = nil
                return
            }
            share = (HealthScorePillar(rawValue: id), weight)
        }
    }

    /// The reason the server gives a pillar it withheld for safety
    /// signposting (web `crisis_signposting`).
    public static let crisisReason = "crisis_signposting"

    /// The pillars withheld for safety signposting, in the server's order.
    /// These are named at rest with the safety line, never with a number.
    public var safetyPillars: [HealthScorePillar] {
        pillars.filter { $0.reason == Self.crisisReason }.map(\.id)
    }

    /// The pillars that scored, in the server's order.
    public var scoredPillars: [Pillar] {
        pillars.filter { $0.score != nil }
    }

    /// The pillars withheld for safety signposting, as rows.
    public var safetyRows: [Pillar] {
        pillars.filter { $0.reason == Self.crisisReason }
    }

    /// One row that may fail to decode without costing the others.
    private struct Tolerant: Decodable {
        let pillar: Pillar?
        init(from decoder: Decoder) throws {
            pillar = try? Pillar(from: decoder)
        }
    }
}

/// The `/api/analytics` envelope, decoded down to the score's pillars.
struct AnalyticsHealthScoreEnvelope: Decodable, Sendable {
    let healthScore: HealthScorePillarReport?

    private enum CodingKeys: String, CodingKey { case healthScore }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A report the client cannot read is no report, not a failed page.
        healthScore = try? c.decodeIfPresent(HealthScorePillarReport.self, forKey: .healthScore)
    }
}

public extension AnalyticsRepository {
    /// The pillar report of the health score (`GET /api/analytics`), or
    /// `nil` when the server sends none. Read where the panel or the safety
    /// line needs it; the snapshot stays the source of the number itself.
    func healthScorePillars() async throws -> HealthScorePillarReport? {
        let req: APIRequest<AnalyticsHealthScoreEnvelope> = .get("/api/analytics")
        return try await api.send(req).healthScore
    }
}

// MARK: - The health score's course

/// `GET /api/insights/score-history?score=HEALTH_SCORE&days=<n>` (server
/// v1.42+, the route the web's Health score page charts): the stored daily
/// score, oldest first. Only the values are kept; `seamBreak` and the usual
/// band stay on the server until a surface needs them.
struct ScoreHistoryEnvelope: Decodable, Sendable {
    struct Point: Decodable, Sendable {
        let day: String
        let value: Double
    }

    let points: [Point]

    private enum CodingKeys: String, CodingKey { case points }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = try c.decodeIfPresent([Point].self, forKey: .points) ?? []
    }

    /// The values in day order, oldest first, whatever order the wire had.
    var values: [Double] {
        points.sorted { $0.day < $1.day }.map(\.value)
    }
}

public extension AnalyticsRepository {
    /// The health score's daily course over the last `days`, oldest first.
    /// Empty when the server has no stored days.
    ///
    /// The request names the payload, not the envelope: `send` unwraps
    /// `{ data, error }` itself. Typed as `APIEnvelope<…>` it unwrapped the
    /// outer envelope, then read the payload as a second envelope without a
    /// `data` key, so every course arrived empty (build 328 drew none).
    func healthScoreHistory(days: Int) async throws -> [Double] {
        let req: APIRequest<ScoreHistoryEnvelope> = .get(
            "/api/insights/score-history",
            query: [("score", "HEALTH_SCORE"), ("days", String(days))]
        )
        return try await api.send(req).values
    }
}
