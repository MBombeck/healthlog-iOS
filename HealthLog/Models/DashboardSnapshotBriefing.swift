import Foundation

// MARK: - DashboardBriefingState

/// Briefing lifecycle state on `GET /api/dashboard/snapshot` (server
/// `src/lib/dashboard/snapshot.ts` `BriefingState`).
///
/// **v1.16.x tolerant-first decode:** the server enum grew
/// `no-provider` in v1.16.0 and may grow further values. A strict
/// `String`-raw enum would throw `DecodingError.dataCorrupted` on the first
/// unknown value and poison the WHOLE snapshot decode — so unknown raw
/// values map to ``unknown(_:)`` instead of failing. The original raw string
/// is retained for logging/diagnostics only; render paths treat `.unknown`
/// like "no usable signal" (deterministic fallback, never a spinner).
public enum DashboardBriefingState: Codable, Sendable, Hashable {
    /// Fresh cached briefing delivered in `briefing`.
    case ready
    /// Cache stale/missing but a provider is configured — a warm pass will
    /// refill it. May still carry the LAST briefing via `briefingStale`.
    case preparing
    /// Coach/briefing feature disabled for this account.
    case disabled
    /// v1.16.0 — stale-or-missing cache AND no AI provider configured
    /// anywhere, so no warm pass will ever fill it. Clients stop waiting:
    /// render the deterministic fallback prose, never a "preparing" state.
    case noProvider
    /// Forward-compat arm: any raw value this client does not know yet.
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "ready": self = .ready
        case "preparing": self = .preparing
        case "disabled": self = .disabled
        case "no-provider": self = .noProvider
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .ready: "ready"
        case .preparing: "preparing"
        case .disabled: "disabled"
        case .noProvider: "no-provider"
        case let .unknown(raw): raw
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        try self.init(rawValue: container.decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

// MARK: - DashboardSnapshotBriefing

/// Thin, tolerant projection of the briefing slot on the
/// `GET /api/dashboard/snapshot` payload (server v1.7.0+, fields per
/// `docs/api/openapi.yaml` `DashboardSnapshot`). Decodes ONLY the four
/// briefing fields — the rest of the snapshot (tiles / extras /
/// layoutCatalogue / metricStates) is ignored by `Codable`, so an unrelated
/// snapshot schema change can never break this read.
///
/// **v1.16.x additive contract:**
/// - `briefingState` decodes tolerantly (see ``DashboardBriefingState``).
/// - `briefingStale` (required since v1.15.20) decodes with a `false`
///   default so the same DTO works against ≤v1.15.19 servers.
/// - When `briefingStale == true`, `briefing` carries the LAST generated
///   briefing and `briefingUpdatedAt` its generation instant — render that
///   text with its timestamp instead of a "preparing" state.
///
/// **v1.27.7 additive (`scoreRings`):** the same snapshot payload gained the
/// user-selected hero score rings (`scoreRings[]`, server-resolved for TODAY,
/// selection-ordered). Decoded tolerantly — absent (older server) or an
/// unparseable element degrades to `[]`, never failing the snapshot read.
public struct DashboardSnapshotBriefing: Codable, Sendable, Hashable {
    /// Cached daily briefing (same `DailyBriefing` shape the generate
    /// endpoint emits). `nil` when nothing usable is cached.
    public let briefing: DailyBriefing?
    public let briefingState: DashboardBriefingState
    /// Generation instant of `briefing` (ISO8601 on the wire). `nil` when no
    /// briefing was ever generated.
    public let briefingUpdatedAt: Date?
    /// `true` when `briefing` is the last good (expired-TTL) briefing while a
    /// refresh is pending (`preparing`) or impossible (`no-provider`).
    public let briefingStale: Bool
    /// **v1.27.7** — the user-selected hero score rings the server resolved for
    /// TODAY, in selection order. Only rings WITH data appear; a missing entry
    /// means no data or a disabled module (never zero). Empty on older servers
    /// (field absent) — the hero self-suppresses.
    public let scoreRings: [DashboardScoreRing]
    /// **v1.34.0** — the rebuilt composite Health Score. This snapshot slot is
    /// the ONLY wire that carries the flat, client-shaped score DTO; the
    /// `/api/analytics` `healthScore` field became the server's internal
    /// `HealthScoreReport` in the same release and no longer decodes here.
    ///
    /// `null` when the rollup coverage is cold or the composite is not `ok` —
    /// an honest "no score yet", never a zero.
    public let healthScore: HealthScore?
    /// **The `briefing` capability** (server v1.39
    /// `briefingAi`), applied on every server read after the cache: while it is
    /// unavailable the server nulls `briefing`. `nil` on an older server or an
    /// older cached body.
    public let briefingAi: AICapabilityState?
    /// **#115 · 1.1 (server v1.39)** — `tiles.weightTrend`: which way a weight
    /// change counts as progress, judged by the server against the person's
    /// own target. A snapshot without the block resolves to the server's
    /// documented reading (``WeightTrendJudgement/legacyReading``, `up-bad`);
    /// only a block whose shape this build cannot read at all stays `nil`, so
    /// the tile colours nothing rather than guessing.
    public let weightTrend: WeightTrendJudgement?
    /// **1.5 VERDICTS (#135, server v1.43)** — `tiles.directions`: per
    /// measurement type (`WEIGHT`, `BLOOD_PRESSURE_SYS`, …), which way a change
    /// counts for this person. Empty on an older server and on a block this
    /// build cannot read; a row it cannot read is dropped on its own.
    public let directions: [String: TrendVerdict]
    /// **#182 A8 (server v1.48)** — `medsToday.scheduledTodayAt`: the slot
    /// instants of the doses `scheduledToday` counts, ascending (as-needed
    /// doses and those of a medication paused or ended earlier today left
    /// out). `nil` when absent: an older server, or a snapshot it cached.
    public let scheduledTodayAt: [Date]?
    /// N5 (bughunt 6): `extras: null` on the wire. The server skips the thick
    /// phase (and with it the Health Score) while the rollups are still
    /// warming, so a `null` score then means "being prepared", not "not
    /// enough data". `false` when `extras` is present or absent altogether.
    public let rollupsWarming: Bool
    /// **Server 1.50 (HealthLog#1577)** — `tiles.order`: the widget ids of
    /// Home's tile row, pinned first, then those with something to say, then
    /// the rest by saved order. `nil` on an older server (Home stays as it
    /// was) and on a block this build cannot read.
    public let tileOrder: [String]?
    /// `tiles.attention`: why a tile moved forward. Empty on an older server;
    /// a reason this build cannot read is left out on its own.
    public let tileAttention: [String: DashboardTileAttention]
    /// `tiles.comparison`: the server's verdict on each tile's two means.
    /// Empty on an older server; an entry this build cannot read is left out.
    public let tileComparison: [String: DashboardTileComparison]

    public init(
        briefing: DailyBriefing? = nil,
        briefingState: DashboardBriefingState,
        briefingUpdatedAt: Date? = nil,
        briefingStale: Bool = false,
        scoreRings: [DashboardScoreRing] = [],
        healthScore: HealthScore? = nil,
        briefingAi: AICapabilityState? = nil,
        weightTrend: WeightTrendJudgement? = .legacyReading,
        directions: [String: TrendVerdict] = [:],
        scheduledTodayAt: [Date]? = nil,
        rollupsWarming: Bool = false,
        tileOrder: [String]? = nil,
        tileAttention: [String: DashboardTileAttention] = [:],
        tileComparison: [String: DashboardTileComparison] = [:]
    ) {
        self.briefing = briefing
        self.briefingState = briefingState
        self.briefingUpdatedAt = briefingUpdatedAt
        self.briefingStale = briefingStale
        self.scoreRings = scoreRings
        self.healthScore = healthScore
        self.briefingAi = briefingAi
        self.weightTrend = weightTrend
        self.directions = directions
        self.scheduledTodayAt = scheduledTodayAt
        self.rollupsWarming = rollupsWarming
        self.tileOrder = tileOrder
        self.tileAttention = tileAttention
        self.tileComparison = tileComparison
    }

    private enum CodingKeys: String, CodingKey {
        case briefing, briefingState, briefingUpdatedAt, briefingStale, scoreRings, healthScore, briefingAi, tiles
        case medsToday, extras
    }

    private enum MedsTodayKeys: String, CodingKey {
        case scheduledTodayAt
    }

    private enum TilesKeys: String, CodingKey {
        case weightTrend, directions, order, attention, comparison
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // The briefing object itself is tolerant: a shape this client can't
        // parse degrades to nil (render falls back deterministically) instead
        // of failing the snapshot — the cached text is server-free-form.
        briefing = try? c.decodeIfPresent(DailyBriefing.self, forKey: .briefing)
        // Absent state (pre-v1.7.0 caches) maps to the unknown arm — render
        // paths treat it like "no usable signal", never a spinner.
        briefingState = try c.decodeIfPresent(DashboardBriefingState.self, forKey: .briefingState)
            ?? .unknown("")
        briefingUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .briefingUpdatedAt)
        // Compat ≤v1.15.19: field absent → false (never stale).
        briefingStale = try c.decodeIfPresent(Bool.self, forKey: .briefingStale) ?? false
        // v1.27.7 — tolerant, lossy ring decode. Absent field → []; an element
        // whose id is outside this client's closed set is skipped (never fails
        // the whole array). Selection order is preserved for the survivors.
        if let rows = try? c.decodeIfPresent([DashboardScoreRing.SkipUnknown].self, forKey: .scoreRings) {
            scoreRings = rows.compactMap(\.ring)
        } else {
            scoreRings = []
        }
        // v1.34.0 — the composite score. Tolerant: `null` (cold coverage), an
        // absent field (older server) and a shape this client cannot parse all
        // degrade to nil, so the score never poisons the snapshot read.
        healthScore = try? c.decodeIfPresent(HealthScore.self, forKey: .healthScore)
        briefingAi = try? c.decodeIfPresent(AICapabilityState.self, forKey: .briefingAi)
        weightTrend = Self.decodeWeightTrend(from: c)
        directions = Self.decodeDirections(from: c)
        scheduledTodayAt = Self.decodeScheduledTodayAt(from: c)
        rollupsWarming = c.contains(.extras) && ((try? c.decodeNil(forKey: .extras)) ?? false)
        let tiles = try? c.nestedContainer(keyedBy: TilesKeys.self, forKey: .tiles)
        tileOrder = try? tiles?.decodeIfPresent([String].self, forKey: .order)
        tileAttention = ((try? tiles?.decodeIfPresent([String: LossyAttention].self, forKey: .attention)) ?? [:])
            .compactMapValues(\.value)
        tileComparison = ((try? tiles?.decodeIfPresent(
            [String: DashboardTileComparison.Lossy].self, forKey: .comparison
        )) ?? [:]).compactMapValues(\.value)
    }

    private struct LossyAttention: Decodable {
        let value: DashboardTileAttention?

        init(from decoder: Decoder) throws {
            value = try? DashboardTileAttention(from: decoder)
        }
    }

    /// `medsToday.scheduledTodayAt`, tolerant: an absent block or field is
    /// `nil`, an instant this build cannot parse is left out, and the rest
    /// stays in the server's order.
    private static func decodeScheduledTodayAt(from c: KeyedDecodingContainer<CodingKeys>) -> [Date]? {
        guard let meds = try? c.nestedContainer(keyedBy: MedsTodayKeys.self, forKey: .medsToday),
              let raw = try? meds.decodeIfPresent([String].self, forKey: .scheduledTodayAt) else { return nil }
        return raw.compactMap { ISO8601DateFormatter.fractional.date(from: $0) ?? ISO8601DateFormatter.plain.date(from: $0) }
    }

    /// `tiles.directions`, row by row: an absent block (a server before v1.43)
    /// or one that is not an object is `[:]`, a row this build cannot read is
    /// left out, never the snapshot.
    private static func decodeDirections(from c: KeyedDecodingContainer<CodingKeys>) -> [String: TrendVerdict] {
        guard let tiles = try? c.nestedContainer(keyedBy: TilesKeys.self, forKey: .tiles),
              let rows = try? tiles.decodeIfPresent([String: LossyVerdict].self, forKey: .directions) else { return [:] }
        return rows.compactMapValues(\.verdict)
    }

    private struct LossyVerdict: Decodable {
        let verdict: TrendVerdict?

        init(from decoder: Decoder) throws {
            verdict = try? TrendVerdict(from: decoder)
        }
    }

    /// `tiles.weightTrend`, tolerant. Absent `tiles` or absent block → the
    /// server's documented `up-bad` reading; a block that fails to decode →
    /// `nil` (no judgement), never a guess and never a failed snapshot.
    private static func decodeWeightTrend(from c: KeyedDecodingContainer<CodingKeys>) -> WeightTrendJudgement? {
        guard let tiles = try? c.nestedContainer(keyedBy: TilesKeys.self, forKey: .tiles),
              tiles.contains(.weightTrend),
              (try? tiles.decodeNil(forKey: .weightTrend)) == false else { return .legacyReading }
        return try? tiles.decode(WeightTrendJudgement.self, forKey: .weightTrend)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(briefing, forKey: .briefing)
        try c.encode(briefingState, forKey: .briefingState)
        try c.encodeIfPresent(briefingUpdatedAt, forKey: .briefingUpdatedAt)
        try c.encode(briefingStale, forKey: .briefingStale)
        try c.encode(scoreRings, forKey: .scoreRings)
        try c.encodeIfPresent(healthScore, forKey: .healthScore)
        try c.encodeIfPresent(briefingAi, forKey: .briefingAi)
        if weightTrend != nil || !directions.isEmpty || tileOrder != nil || !tileAttention.isEmpty
            || !tileComparison.isEmpty
        {
            var tiles = c.nestedContainer(keyedBy: TilesKeys.self, forKey: .tiles)
            try tiles.encodeIfPresent(weightTrend, forKey: .weightTrend)
            if !directions.isEmpty { try tiles.encode(directions, forKey: .directions) }
            try tiles.encodeIfPresent(tileOrder, forKey: .order)
            if !tileAttention.isEmpty { try tiles.encode(tileAttention, forKey: .attention) }
            if !tileComparison.isEmpty { try tiles.encode(tileComparison, forKey: .comparison) }
        }
        if let scheduledTodayAt {
            var meds = c.nestedContainer(keyedBy: MedsTodayKeys.self, forKey: .medsToday)
            try meds.encode(
                scheduledTodayAt.map { ISO8601DateFormatter.fractional.string(from: $0) },
                forKey: .scheduledTodayAt
            )
        }
    }
}

// MARK: - Render policy

/// What the briefing surface should paint for a given snapshot slot. Pure
/// reducer (unit-tested) so every consumer agrees on the same branch order.
public enum DashboardBriefingRenderPolicy: Equatable, Sendable {
    /// Render the briefing prose. `stale == true` → show the small
    /// "Stand HH:MM" caption from `asOf` (the briefingStale honesty
    /// contract) instead of any preparing state.
    case prose(DailyBriefing, asOf: Date?, stale: Bool)
    /// No server prose and none will come (`no-provider`, unknown states,
    /// or a `ready`/`preparing` slot without content the client can use) —
    /// render the deterministic local fallback (the b155 A3
    /// period-narrative / Statistik-Mode path). NEVER a spinner.
    case deterministicFallback
    /// Provider configured, warm pass in flight, nothing cached yet — a calm
    /// preparing hint is honest here (content IS coming).
    case preparing
    /// Feature disabled for the account — render nothing.
    case hidden
}

public extension DashboardSnapshotBriefing {
    /// Canonical state→render mapping. Branch order is the contract:
    /// 1. A stale-but-delivered briefing ALWAYS renders (with timestamp) —
    ///    it beats both `preparing` and `no-provider`.
    /// 2. `ready` with content renders fresh prose.
    /// 3. `disabled` hides the surface.
    /// 4. `no-provider` + every unknown/contentless state degrades to the
    ///    deterministic fallback — never a spinner the server can't resolve.
    /// 5. Only `preparing` without stale content shows a preparing hint.
    var renderPolicy: DashboardBriefingRenderPolicy {
        // The `briefing` capability wins over any text in the
        // slot: no model prose while it is unavailable (the server maps the
        // state the same way: `no_provider` → deterministic, else hidden).
        if let briefingAi, !briefingAi.isAvailable {
            return briefingAi.reason == .noProvider ? .deterministicFallback : .hidden
        }
        if briefingStale, let briefing {
            return .prose(briefing, asOf: briefingUpdatedAt, stale: true)
        }
        switch briefingState {
        case .ready:
            guard let briefing else { return .deterministicFallback }
            return .prose(briefing, asOf: briefingUpdatedAt, stale: false)
        case .disabled:
            return .hidden
        case .noProvider, .unknown:
            return .deterministicFallback
        case .preparing:
            return .preparing
        }
    }

    /// The briefing a surface may paint as prose right now (fresh or stale),
    /// `nil` otherwise. Convenience over ``renderPolicy`` for callers that
    /// only need the content arm.
    var deliverableBriefing: DailyBriefing? {
        if case let .prose(briefing, _, _) = renderPolicy { return briefing }
        return nil
    }
}

// MARK: - Tile attention (server 1.50)

/// Why a tile moved forward in Home's row (`tiles.attention`), strongest
/// first: the latest reading lies outside the person's target band, the past
/// week moved clearly, or a reading arrived today. The server already ordered
/// the row by it; the app only reads it.
public enum DashboardTileAttention: String, Codable, Sendable, Hashable, CaseIterable {
    case range, change, today
}
