import Foundation

/// **v1.27.7 — the closed set of hero score-ring ids.**
///
/// Mirrors the server `SCORE_RING_IDS` (`src/lib/dashboard-layout.ts`) — the
/// only ids a user may feature as a dashboard hero ring. `selectedScoreRings`
/// persists a subset (max ``maxSelected``) of these via the widgets PUT; the
/// snapshot resolves them into ``DashboardScoreRing`` rows for TODAY.
///
/// Codable via the raw value: an unknown raw (a future server ring id) THROWS,
/// which the tolerant ``DashboardScoreRing`` array decode skips — so a new
/// server ring never poisons the whole array.
public enum ScoreRingID: String, Codable, Sendable, CaseIterable, Hashable {
    case readiness = "READINESS"
    case recovery = "RECOVERY_SCORE"
    case sleepScore = "SLEEP_SCORE"
    case medCompliance = "MED_COMPLIANCE"

    /// Server `MAX_SELECTED_SCORE_RINGS` — at most three rings on the hero.
    public static let maxSelected = 3

    /// Server `DEFAULT_SELECTED_SCORE_RINGS` — the resolver's default when the
    /// user has never chosen (medication progress is the one ring that needs no
    /// wearable). Used to pre-select the picker when the layout carries none.
    public static let defaultSelection: [ScoreRingID] = [.medCompliance]

    /// Localized short label under the hero ring + in the selection UI. Reuses
    /// the existing derived-score title keys where they exist so the hero and
    /// the Insights score cards read the same names.
    public var label: String {
        switch self {
        case .readiness: String(localized: "Readiness")
        case .recovery: String(localized: "Recovery")
        case .sleepScore: String(localized: "Sleep score")
        case .medCompliance: String(localized: "Medication")
        }
    }
}

/// **v1.27.27 / parity Build 4 · 4.8 — a member of the hero ring ORDER.**
///
/// Mirrors the server `HERO_RING_IDS` (`src/lib/dashboard-layout.ts:414`): the
/// health-score anchor plus the selectable ``ScoreRingID`` set. The anchor has
/// no on/off toggle — it is always present — but it IS positionable, which is
/// the whole point of `heroRingOrder`: "always start with the health score by
/// default, but let the user reorder" (server comment, `:420-426`).
public enum HeroRingID: String, Codable, Sendable, CaseIterable, Hashable {
    /// Server `HEALTH_SCORE_RING_ID` — the anchor ring, always in the order.
    case healthScore = "HEALTH_SCORE"
    case readiness = "READINESS"
    case recovery = "RECOVERY_SCORE"
    case sleepScore = "SLEEP_SCORE"
    case medCompliance = "MED_COMPLIANCE"
    /// Server 1.51 (#232): today's place in the cycle. A start-page ring
    /// only, behind ``ServerFeatureKey/dashboardHeroRings``; never in the
    /// snapshot's `scoreRings` and never offered to an older server.
    case cycle = "CYCLE"

    /// Server `MAX_HERO_RING_ORDER` before 1.51 — the anchor plus up to three
    /// score rings. With ``ServerFeatureKey/dashboardHeroRings`` the order
    /// has no cap of its own (``HeroRingChoice``).
    public static let maxOrderLength = ScoreRingID.maxSelected + 1

    /// The hero-order member for a selectable score ring.
    public init(_ ring: ScoreRingID) {
        switch ring {
        case .readiness: self = .readiness
        case .recovery: self = .recovery
        case .sleepScore: self = .sleepScore
        case .medCompliance: self = .medCompliance
        }
    }

    /// The selectable score ring behind this member, or `nil` for the anchor.
    public var scoreRing: ScoreRingID? {
        ScoreRingID(rawValue: rawValue)
    }

    /// Localized label — the anchor's own name, the cycle's, else the score ring's.
    public var label: String {
        switch self {
        case .healthScore: String(localized: "Health score", comment: "Hero anchor ring label")
        case .cycle: String(localized: "Cycle")
        default: scoreRing?.label ?? rawValue
        }
    }

    /// Server `resolveHeroRingOrder` (`dashboard-layout.ts:457-478`) mirrored
    /// client-side: keep the entries that are actually available (the anchor
    /// plus the CURRENT selection), dedupe, then append any available id the
    /// stored order never mentioned. A stale or over-long array is clamped, not
    /// rejected — exactly what the server does on read.
    public static func resolved(
        order: [HeroRingID]?,
        selected: [ScoreRingID]
    ) -> [HeroRingID] {
        let available = [HeroRingID.healthScore] + selected.map(HeroRingID.init)
        let availableSet = Set(available)
        var seen = Set<HeroRingID>()
        var out = (order ?? []).filter { availableSet.contains($0) && seen.insert($0).inserted }
        out += available.filter { !seen.contains($0) }
        return Array(out.prefix(maxOrderLength))
    }
}

/// **v1.27.7 — one resolved hero score ring off `GET /api/dashboard/snapshot`.**
///
/// Wire-mirror of a `scoreRings[]` element (server `DashboardSnapshotResponse`,
/// `docs/api/openapi.yaml`). The server resolves each user-selected ring for
/// TODAY and returns ONLY the rings that have data, in selection order — a
/// missing entry means "no data or a disabled module", NEVER zero.
///
/// iOS **renders only**. READINESS / RECOVERY_SCORE / SLEEP_SCORE ride the
/// derived engines; MED_COMPLIANCE is today's dose progress off the
/// server-ledger `medsToday` tally (`score` = rounded 0..100 progress, `doses`
/// = the taken/scheduled pair, band green/yellow only — never red). Never
/// recompute client-side (PROJECT_GUIDE.md Med-Compliance rule).
public struct DashboardScoreRing: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: ScoreRingID
    /// Server-rounded 0..100 score (dose progress for MED_COMPLIANCE).
    public let score: Int
    /// Server band token, `green` / `yellow` / `red`, rendered as-is via the
    /// signal-dot mapping; MED_COMPLIANCE never emits `red`. `nil` on a
    /// READINESS or SLEEP_SCORE ring that is not fresh (server 1.50: a band is a statement
    /// about today) and on any off-contract value; such a ring stays, it
    /// only carries no colour (``shownBand``).
    public let band: String?
    /// MED_COMPLIANCE only — today's dose tally behind the progress score, for a
    /// "taken/scheduled" ring label (e.g. 1/3). `nil` on the derived rings.
    public let doses: Doses?
    /// READINESS and SLEEP_SCORE (server 1.50): `false` when the score rests
    /// on an earlier day (for the sleep score: an older night). `nil` on the other rings and on a 1.49 server, which
    /// reads as before (a ring about today).
    public let fresh: Bool?
    /// READINESS and SLEEP_SCORE (server 1.50): the local calendar day
    /// (`YYYY-MM-DD`) the score rests on, the wake day for the sleep score,
    /// for "Zuletzt 81 am 24.11.".
    public let asOfDay: String?
    /// RECOVERY_SCORE only (server 1.50): the raw source of the row the
    /// ring shows (`WHOOP`, `OURA`, `COMPUTED`, ...), so a renderer can name
    /// the device the way the device-values card does.
    public let source: String?

    public struct Doses: Codable, Sendable, Equatable, Hashable {
        public let taken: Int
        public let scheduled: Int

        public init(taken: Int, scheduled: Int) {
            self.taken = taken
            self.scheduled = scheduled
        }
    }

    public init(
        id: ScoreRingID,
        score: Int,
        band: String?,
        doses: Doses? = nil,
        fresh: Bool? = nil,
        asOfDay: String? = nil,
        source: String? = nil
    ) {
        self.id = id
        self.score = score
        self.band = band
        self.doses = doses
        self.fresh = fresh
        self.asOfDay = asOfDay
        self.source = source
    }

    /// `id` and `score` stay strict (no ring without them); everything the
    /// ring only describes itself with decodes tolerantly, so a `null` band
    /// or a mistyped 1.50 field never drops the ring through ``SkipUnknown``.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(ScoreRingID.self, forKey: .id)
        score = try c.decode(Int.self, forKey: .score)
        band = try? c.decodeIfPresent(String.self, forKey: .band)
        doses = try? c.decodeIfPresent(Doses.self, forKey: .doses)
        fresh = try? c.decodeIfPresent(Bool.self, forKey: .fresh)
        asOfDay = try? c.decodeIfPresent(String.self, forKey: .asOfDay)
        source = try? c.decodeIfPresent(String.self, forKey: .source)
    }

    private enum CodingKeys: String, CodingKey {
        case id, score, band, doses, fresh, asOfDay, source
    }

    /// `true` when the server says the score rests on an earlier day
    /// (`fresh == false`), the same reading as
    /// `WellnessScorePresentation.isStale`. A server without the field reads
    /// as a ring about today.
    public var isStale: Bool {
        fresh == false
    }

    /// The number the ring may show in its centre: none for a stale score,
    /// whose number belongs only in the "Zuletzt 81 am 24.11." line.
    public var shownScore: Int? {
        isStale ? nil : score
    }

    /// The band the ring may carry: only a score about today has one. `nil`
    /// means a neutral ring without colour, never a dropped ring.
    public var shownBand: String? {
        isStale ? nil : band
    }

    /// 0…1 ring fill (`score ÷ 100`, clamped). Never extrapolated.
    /// A stale score has no fill: its ring is the empty track.
    public var fraction: Double {
        guard let score = shownScore else { return 0 }
        return max(0, min(1, Double(score) / 100))
    }

    /// The short label under the ring.
    public var label: String {
        id.label
    }

    /// MED_COMPLIANCE "taken/scheduled" caption (e.g. "1/3"), or `nil` for the
    /// derived rings (their caption is the band word, resolved by the view).
    public var dosesCaption: String? {
        guard let doses else { return nil }
        return "\(doses.taken)/\(doses.scheduled)"
    }
}

// MARK: - Tolerant array decode

public extension DashboardScoreRing {
    /// Lossy per-element wrapper: a ring whose `id` is outside this client's
    /// closed ``ScoreRingID`` set (a future server ring) decodes to `nil` and is
    /// dropped, so one unknown id never throws away the whole `scoreRings`
    /// array. Selection order is preserved for the survivors.
    struct SkipUnknown: Decodable, Sendable {
        public let ring: DashboardScoreRing?

        public init(from decoder: Decoder) throws {
            ring = try? DashboardScoreRing(from: decoder)
        }
    }
}
