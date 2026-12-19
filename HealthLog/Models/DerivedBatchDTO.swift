import Foundation

/// Wire-form mirror of `GET /api/insights/derived/batch?metrics=<CSV>` (server
/// v1.10.0, route `src/app/api/insights/derived/batch/route.ts`, schema
/// `DerivedBatchResponse` in `docs/api/openapi.yaml`).
///
/// **One request resolves the whole derived-overview grid.** The server loads
/// the profile once, fans out the requested metrics under a bounded limiter,
/// and returns a map keyed by the per-request token (`<ID>` or `<ID>:<type>`).
/// Each value is the SAME flat `Derived<T>` envelope the single-metric route
/// returns (``DerivedMetricDTO``), so iOS decodes one shape. This collapses the
/// 8–14 concurrent single-metric requests the Insights cold-mount used to fan
/// out — the shared-Prisma-pool starvation the server flags as a
/// hang-then-recover.
///
/// `api.send` unwraps the `{ data, error, meta }` envelope, so this type
/// mirrors only the inner `data` object (`{ metrics: { … } }`).
public struct DerivedBatchResponse: Codable, Sendable, Equatable {
    /// Map keyed by the per-request token; each value is the standard
    /// single-metric envelope.
    public let metrics: [String: DerivedMetricDTO]

    public init(metrics: [String: DerivedMetricDTO]) {
        self.metrics = metrics
    }

    private enum CodingKeys: String, CodingKey {
        case metrics
    }

    /// N9 (bughunt 6): one metric this build cannot read drops on its own.
    /// The synthesized decoder failed the whole batch and the grid went empty.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let boxes = try c.decode([String: LossyDerivedMetric].self, forKey: .metrics)
        metrics = boxes.compactMapValues(\.value)
    }
}

/// Wraps one batch entry whose decode may fail without failing the batch.
private struct LossyDerivedMetric: Decodable {
    let value: DerivedMetricDTO?
    init(from decoder: Decoder) throws {
        value = try? DerivedMetricDTO(from: decoder)
    }
}

// MARK: - Waiting for today's scores (wo-173)

public extension DerivedMetricDTO {
    /// The composite scores the overview tiles ring (Readiness, Sleep,
    /// Recovery, Stress, Strain).
    static let compositeScoreIDs: Set<String> = [
        "READINESS", "SLEEP_SCORE", "RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE"
    ]

    /// `true` when this envelope is not yet today's answer: the server is
    /// still computing it, or it is a composite score that rests on an
    /// earlier day (`fresh == false`) or carries no number.
    ///
    /// Read in the morning before the night is uploaded, the grid says exactly
    /// that. Kept for the whole day, it froze the tiles on "not from today"
    /// while the sheet and the home screen already showed today's numbers.
    var awaitsTodaysScore: Bool {
        if revalidating == true { return true }
        guard Self.compositeScoreIDs.contains(metric) else { return false }
        return value?.fresh == false || value?.score == nil
    }
}

/// A grid still waiting for today's scores is stale at once
/// (`CacheKey.staleAfterWhenEmpty`): it paints from the cache, and the next
/// read asks the server again.
extension DerivedBatchResponse: EmptyCacheAnswer {
    public var isEmptyAnswer: Bool {
        metrics.values.contains(where: \.awaitsTodaysScore)
    }
}

/// The single route's row follows the grid's rule (the score sheet re-reads
/// the assessment through it).
extension DerivedMetricDTO: EmptyCacheAnswer {
    public var isEmptyAnswer: Bool {
        awaitsTodaysScore
    }
}
