import Foundation

/// `GET /api/insights/generate`: the read-only briefing read (server
/// `src/lib/insights/briefing-request/read.ts`).
///
/// M1 (bughunt 6): the app used to read the briefing through the generating
/// `POST`, which ran the whole provider chain inline (108 s in #1499), was cut
/// off by the app after 20 s, and fired a fresh generation on every app start
/// and pull. The `GET` serves the cached briefing at once, warms out of band
/// when it is stale, and carries the honesty signals the empty state needs.
///
/// **Update path.** The SWR row `.dailyBriefing(day:)` used to hold a bare
/// ``AIInsightResponse``. Such a blob still decodes: it becomes a read with
/// that payload and no signals.
public struct DailyBriefingRead: Codable, Sendable, Hashable {
    /// The briefing payload, `nil` while the server has none for today.
    public let insights: AIInsightResponse?
    /// `true` while the server warms a fresh briefing out of band. The app
    /// polls a few times, then stops.
    public let revalidating: Bool
    /// `false` when no AI provider is configured anywhere; `nil` when unsent.
    public let hasProvider: Bool?
    /// The last generation attempt failed.
    public let generationFailed: Bool
    /// `timeout`, `auth`, `rate-limit` or another class; drives the hint.
    public let generationFailureClass: String?
    /// `ungrounded` when the grounding gate withheld the briefing.
    public let briefingOmittedReason: String?

    public init(
        insights: AIInsightResponse?,
        revalidating: Bool = false,
        hasProvider: Bool? = nil,
        generationFailed: Bool = false,
        generationFailureClass: String? = nil,
        briefingOmittedReason: String? = nil
    ) {
        self.insights = insights
        self.revalidating = revalidating
        self.hasProvider = hasProvider
        self.generationFailed = generationFailed
        self.generationFailureClass = generationFailureClass
        self.briefingOmittedReason = briefingOmittedReason
    }

    private enum CodingKeys: String, CodingKey {
        case insights, cached, revalidating, hasProvider, generationFailed
        case generationFailureClass, briefingOmittedReason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let isEnvelope = c.contains(.insights) || c.contains(.revalidating) || c.contains(.cached)
        guard isEnvelope else {
            // A pre-M1 cache row: the bare generate payload.
            self.init(insights: try? AIInsightResponse(from: decoder))
            return
        }
        // Every part on its own: an unreadable payload never hides the
        // signals that explain it, and the other way round.
        self.init(
            insights: try? c.decodeIfPresent(AIInsightResponse.self, forKey: .insights),
            revalidating: (try? c.decodeIfPresent(Bool.self, forKey: .revalidating)) ?? false,
            hasProvider: try? c.decodeIfPresent(Bool.self, forKey: .hasProvider),
            generationFailed: (try? c.decodeIfPresent(Bool.self, forKey: .generationFailed)) ?? false,
            generationFailureClass: try? c.decodeIfPresent(String.self, forKey: .generationFailureClass),
            briefingOmittedReason: try? c.decodeIfPresent(String.self, forKey: .briefingOmittedReason)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(insights, forKey: .insights)
        try c.encode(revalidating, forKey: .revalidating)
        try c.encodeIfPresent(hasProvider, forKey: .hasProvider)
        try c.encode(generationFailed, forKey: .generationFailed)
        try c.encodeIfPresent(generationFailureClass, forKey: .generationFailureClass)
        try c.encodeIfPresent(briefingOmittedReason, forKey: .briefingOmittedReason)
    }

    /// **The one rule for "the card can show it" (HealthLog#1499).** The
    /// briefing card shows the briefing paragraph, and without one the AI
    /// summary; blank text is nothing. The store's ``DailyBriefingStore/paragraphContent``
    /// and the read's own settling below both go through it, so a read never
    /// counts as shown when the card stays empty, and never as missing when
    /// the card has text.
    public static func renderableText(briefing: DailyBriefing?, summary: String?) -> String? {
        // HealthLog#1761 — the summary is model prose too.
        for candidate in [briefing?.paragraph, AIEvidenceBlock.stripped(summary)] {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
        }
        return nil
    }

    /// `true` when the card can show this read.
    public var isRenderable: Bool {
        Self.renderableText(briefing: insights?.dailyBriefing, summary: insights?.summary) != nil
    }

    /// The grounding gate withheld today's briefing. That is today's answer
    /// (the server counts it as fresh and warms nothing): the card says so
    /// and the app does not ask again.
    public var isWithheld: Bool {
        briefingOmittedReason == "ungrounded"
    }

    /// Whether another read can bring something the card can show: the
    /// server is warming one, and nothing shown or withheld is here yet.
    /// Without a warm the read is settled and the empty state stands.
    public var awaitsBriefing: Bool {
        revalidating && !isRenderable && !isWithheld
    }
}

/// A read the card cannot show, and that was not withheld, holds no answer:
/// its cache row stands only for ``CacheKey/staleAfterWhenEmpty``.
extension DailyBriefingRead: EmptyCacheAnswer {
    public var isEmptyAnswer: Bool {
        !isRenderable && !isWithheld
    }
}

/// What the briefing surface says when there is no briefing text (#1499):
/// never the general summary or the weekly review in disguise.
public enum DailyBriefingEmptyState: Sendable, Equatable {
    /// The server is preparing it right now.
    case preparing
    /// The last attempt failed; the class picks the hint.
    case failed(failureClass: String?)
    /// Generated, but withheld by the grounding gate.
    case withheld
    /// Nothing yet; generating is offered as an explicit action.
    case none
}
