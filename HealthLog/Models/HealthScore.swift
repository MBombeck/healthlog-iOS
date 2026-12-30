import Foundation

/// **Health Score v2 (server v1.34.0) — the composite as `GET /api/dashboard/snapshot`
/// emits it under `healthScore`.**
///
/// The server rebuilt the score in v1.34.0 (`feat(analytics): replace health
/// score with reference composite`). The old four-pillar shape
/// (`components: { bp, weight, mood, compliance }` off `/api/analytics`) no
/// longer exists on any wire: `/api/analytics` now carries the internal
/// `HealthScoreReport` (a `composite` / `pillars` / `weightGoal` report with no
/// top-level `score`), while the **snapshot** carries the flat, client-shaped
/// DTO this type mirrors.
///
/// Only ``score``, ``band`` and ``delta`` are contractual. Everything else is
/// decoded **strictly optional** — the server marks eight of the eleven keys
/// optional so older *cached* snapshot cells stay valid, and iOS must never
/// fail a whole snapshot over a field it did not get.
///
/// **Never recomputed.** Every number here is server-resolved; iOS renders.
public struct HealthScore: Codable, Sendable, Hashable {
    /// Composite score 0…100, `Math.round(mean(eligible pillars))`.
    public let score: Int
    /// Server-derived band — green / yellow / red. Tolerant: an unknown future
    /// band token decodes as `nil` rather than throwing the score away.
    public let band: HealthScoreBand?
    /// Week-over-week change, server-rounded. `nil` whenever ``deltaReason`` is
    /// set — the two are mutually exclusive on the wire.
    public let delta: Int?
    /// Coverage-derived confidence in the number (`{ score, band }`).
    public let confidence: HealthScoreConfidence?
    /// The pillars that actually backed this score, in the server's registry
    /// order. Three to eight entries, no duplicates. This is the *identity* of
    /// the number, not a breakdown — the per-pillar values deliberately do not
    /// ride this wire.
    public let composition: [HealthScorePillar]?
    /// **v1.35.0 — "this score runs on a composition the person chose."**
    ///
    /// Server-resolved and mirrored verbatim: `true` when the account's resolved
    /// composition differs from the one its own defaults would resolve to
    /// *today*. An account whose set is narrower only because modules are
    /// switched off is deliberately **not** configured — the modules say what is
    /// recorded, not what should count. iOS never derives this from
    /// ``composition``; the two answer different questions.
    ///
    /// Strictly optional like its siblings: an older cached snapshot cell has no
    /// such key, and "we were not told" must not be painted as "not configured".
    public let configured: Bool?
    /// Why there is no ``delta``. `nil` means "a real delta is present".
    public let deltaReason: HealthScoreDeltaReason?
    /// Algorithm generation behind ``score`` (`SCORE_VERSION`, today `2`).
    public let scoreVersion: Int?
    /// The pillar that pulled the band below the mean's own band — an
    /// explanation of *which* signal set the colour, never a verdict. `nil`
    /// when the mean's band stands on its own.
    public let bandSetter: HealthScorePillar?
    /// **Server 1.50 (HealthLog#1562)** — the ``bandSetter`` pillar's own
    /// band, `yellow` or `red`; `nil` without a setter and on a 1.49 server.
    /// Since HealthLog#1575 ``band`` is again the worse of the number's band
    /// and this one; ``displayBand`` still takes the worse of the two, so a
    /// payload from the short window where ``band`` followed the number never
    /// reads lighter than it is.
    public let bandSetterBand: HealthScoreBand?
    /// **Server 1.50 (#203, HealthLog#1575)** — the band of the number
    /// alone (green from 70, yellow from 50). Differs from ``band`` exactly
    /// when ``bandSetter`` is set. Optional: an older server or a cached
    /// snapshot has none, and ``ringBand`` then falls back to ``band``.
    public let numberBand: HealthScoreBand?
    /// **Server 1.50 (HealthLog#1562)** — the line naming the ``bandSetter``
    /// pillar, worded by the server in the response language ("Blutdruck:
    /// außerhalb des Referenzbereichs"). Shown under the ring wherever the
    /// score stands; `nil` without a setter and on a 1.49 server.
    public let bandSetterLine: String?
    /// Rest-mode annotation — frames the score ("you were resting in this
    /// window"), never changes it. `nil` when no episode is active; the server
    /// omits the annotation entirely rather than sending `active: false`.
    public let restMode: RestModeAnnotation?
    /// **#103 / #115 · 1.3 (server v1.38)** — what the score rests on: how many
    /// distinct areas of health were counted against how many the method
    /// recommends, and the resulting tier. A one-area score is computed with
    /// the same arithmetic as a full one; this is the only thing on the wire
    /// that tells them apart, so every surface that shows the number shows
    /// this beside it. `nil` on older servers / cached cells — then nothing is
    /// claimed about breadth.
    public let scoreBasis: HealthScoreBasis?
    /// **#103 (server v1.38)** — which pillars joined or left since the last
    /// stored day. `nil` when absent or already dismissed server-side state is
    /// not known.
    public let compositionNotice: HealthScoreCompositionNotice?
    /// **Server v1.21.2 — the Tension Verdict** (`tension`): the readiness
    /// signals pull both ways today. Named on the panel as the web does;
    /// `nil` on a coherent day, under a clinical red flag, and on a cached
    /// cell or server without the field.
    public let tension: HealthScoreTension?
    /// #203 (server 1.50, HealthLog#1557): every pillar the score
    /// considered, in registry order, with its value or the worded reason it
    /// did not count. `nil` on an older server and in a snapshot cached
    /// before it; the store then reads the pillars from `/api/analytics`.
    public let pillars: [SnapshotScorePillar]?
    /// The score's one-line name for a compact tile, a string on the score
    /// object (#203, feature `insights.scores-short-labels`). `nil` on a
    /// server without the field and in a snapshot cached before it.
    public let shortLabel: String?

    public init(
        score: Int,
        band: HealthScoreBand?,
        delta: Int?,
        confidence: HealthScoreConfidence? = nil,
        composition: [HealthScorePillar]? = nil,
        configured: Bool? = nil,
        deltaReason: HealthScoreDeltaReason? = nil,
        scoreVersion: Int? = nil,
        bandSetter: HealthScorePillar? = nil,
        restMode: RestModeAnnotation? = nil,
        scoreBasis: HealthScoreBasis? = nil,
        compositionNotice: HealthScoreCompositionNotice? = nil,
        tension: HealthScoreTension? = nil,
        bandSetterBand: HealthScoreBand? = nil,
        bandSetterLine: String? = nil,
        pillars: [SnapshotScorePillar]? = nil,
        numberBand: HealthScoreBand? = nil,
        shortLabel: String? = nil
    ) {
        self.score = score
        self.band = band
        self.delta = delta
        self.confidence = confidence
        self.composition = composition
        self.configured = configured
        self.deltaReason = deltaReason
        self.scoreVersion = scoreVersion
        self.bandSetter = bandSetter
        self.restMode = restMode
        self.scoreBasis = scoreBasis
        self.compositionNotice = compositionNotice
        self.tension = tension
        self.bandSetterBand = bandSetterBand
        self.bandSetterLine = bandSetterLine
        self.pillars = pillars
        self.numberBand = numberBand
        self.shortLabel = shortLabel
    }

    private enum CodingKeys: String, CodingKey {
        case score, band, delta, confidence, composition, configured
        case deltaReason, scoreVersion, bandSetter, restMode
        case scoreBasis, compositionNotice, tension, pillars
        case bandSetterBand, bandSetterLine, numberBand, shortLabel
    }

    /// Strictly optional past the three contractual fields. A malformed
    /// sub-object degrades to `nil` instead of failing the snapshot read: the
    /// live builder sends all eleven keys, but a stale cached cell may carry
    /// fewer, and the OpenAPI schema is known to lag the source (`tension` /
    /// `returnToBand` / `briefingMemory` are undocumented but shipped).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        score = try c.decode(Int.self, forKey: .score)
        // Tolerant band: an unknown token must not cost us the whole score.
        band = try? c.decodeIfPresent(HealthScoreBand.self, forKey: .band)
        delta = try c.decodeIfPresent(Int.self, forKey: .delta)
        confidence = try? c.decodeIfPresent(HealthScoreConfidence.self, forKey: .confidence)
        composition = try? c.decodeIfPresent([HealthScorePillar].self, forKey: .composition)
        configured = try? c.decodeIfPresent(Bool.self, forKey: .configured)
        deltaReason = try? c.decodeIfPresent(HealthScoreDeltaReason.self, forKey: .deltaReason)
        scoreVersion = try? c.decodeIfPresent(Int.self, forKey: .scoreVersion)
        bandSetter = try? c.decodeIfPresent(HealthScorePillar.self, forKey: .bandSetter)
        restMode = try? c.decodeIfPresent(RestModeAnnotation.self, forKey: .restMode)
        scoreBasis = try? c.decodeIfPresent(HealthScoreBasis.self, forKey: .scoreBasis)
        compositionNotice = try? c.decodeIfPresent(HealthScoreCompositionNotice.self, forKey: .compositionNotice)
        tension = try? c.decodeIfPresent(HealthScoreTension.self, forKey: .tension)
        bandSetterBand = try? c.decodeIfPresent(HealthScoreBand.self, forKey: .bandSetterBand)
        bandSetterLine = (try? c.decodeIfPresent(String.self, forKey: .bandSetterLine))
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        numberBand = try? c.decodeIfPresent(HealthScoreBand.self, forKey: .numberBand)
        // A short name of another shape is none, never a lost score.
        shortLabel = try? c.decodeIfPresent(String.self, forKey: .shortLabel)
        // One row that does not decode is dropped, never the score.
        pillars = (try? c.decodeIfPresent([LossyPillar].self, forKey: .pillars))?.compactMap(\.row)
    }

    private struct LossyPillar: Decodable {
        let row: SnapshotScorePillar?
        init(from decoder: Decoder) throws {
            row = try? SnapshotScorePillar(from: decoder)
        }
    }

    /// **The band of the day, and of every surface without the setter line.**
    ///
    /// The worse of the server's ``band`` and ``bandSetterBand``. Since
    /// HealthLog#1575 ``band`` already is that worse band; the second read
    /// keeps a payload from the HealthLog#1562 window, where ``band``
    /// followed the number, from being painted or worded over as "all good". Without
    /// a setter band (1.49, no setter) this is ``band`` exactly as before.
    /// `nil` when the server sent neither: the surfaces then stay neutral.
    ///
    /// Until B7 a missing band fell back to iOS-side thresholds
    /// (green ≥ 67, yellow ≥ 34) — a verdict the server never made.
    public var displayBand: HealthScoreBand? {
        HealthScoreBand.worse(band, bandSetterBand)
    }

    /// **The band the ring and its word stand in where ``bandSetterLine``
    /// stands under them** (#203, HealthLog#1575, as on the web): the
    /// number's own band, ``band`` on a payload without ``numberBand``. A
    /// surface without the setter line (widget, watch) and every sentence
    /// about the day keep reading ``displayBand``.
    public var ringBand: HealthScoreBand? {
        numberBand ?? band
    }
}

// MARK: - Delta narration

public extension HealthScore {
    /// **The narration gate.** `true` when the surface must NOT tell a
    /// week-over-week story for this score.
    ///
    /// A non-null ``deltaReason`` always comes with `delta: null`, so there is
    /// nothing to narrate anyway — but the point is stronger than "hide the
    /// chip": three of the six reasons say **the measurement changed, not the
    /// person** (see ``HealthScoreDeltaReason/isMeasurementArtefact``). A jump
    /// after the server changed how it counts is not news about the user, and
    /// the surface has to keep the two apart.
    var suppressesDeltaNarrative: Bool {
        deltaReason != nil
    }

    /// The delta to narrate as a change in the person, or `nil` when there is
    /// none to tell. Callers render ``deltaReason`` prose instead.
    var narratableDelta: Int? {
        suppressesDeltaNarrative ? nil : delta
    }

    /// The resolved Rest Mode annotation IFF the server flagged it active —
    /// otherwise `nil`. Mirrors the server flag; never a local recompute.
    var activeRestMode: RestModeAnnotation? {
        guard let restMode, restMode.active else { return nil }
        return restMode
    }

    /// **The provenance gate for every surface that shows this number alone.**
    ///
    /// `true` only when the server said so. A missing key (older server, older
    /// cached cell) means we were not told, and a surface that painted an
    /// untold flag as a claim would be inventing provenance — so absence reads
    /// as "say nothing", never as "configured".
    var runsOnChosenComposition: Bool {
        configured == true
    }
}

// MARK: - Score basis (#103, server v1.38)

/// `HealthScoreBasis` — resolved server-side (`docs/api/openapi.yaml`):
/// `{ domains, recommended, tier: "full" | "partial" | "minimal", physiological }`.
public struct HealthScoreBasis: Codable, Sendable, Hashable {
    /// Breadth tier. Tolerant: a new word lands on ``unknown``.
    public enum Tier: String, Codable, Sendable, Hashable, TolerantServerEnum {
        case full
        case partial
        case minimal
        case unknown

        public static let unknownFallback = Tier.unknown
        public static let wireVocabulary: StaticString = "health score basis tier"
    }

    /// Distinct areas of health counted (not the pillar count).
    public let domains: Int
    /// Areas the method recommends (a recommendation, not a floor).
    public let recommended: Int
    public let tier: Tier
    /// Whether any counted pillar rests on a physiological measurement.
    public let physiological: Bool

    public init(domains: Int, recommended: Int, tier: Tier, physiological: Bool) {
        self.domains = domains
        self.recommended = recommended
        self.tier = tier
        self.physiological = physiological
    }

    /// Below the recommended breadth — the tile gives the basis line weight.
    public var isNarrow: Bool {
        tier == .partial || tier == .minimal
    }
}

/// `compositionNotice`: pillars that left / joined since the last
/// stored day. Dismissal goes through the server's notice path; the app only
/// renders a notice the server still reports as not dismissed.
public struct HealthScoreCompositionNotice: Codable, Sendable, Hashable {
    public let itemKey: String
    public let left: [HealthScorePillar]
    public let joined: [HealthScorePillar]
    public let dismissed: Bool

    public init(itemKey: String, left: [HealthScorePillar], joined: [HealthScorePillar], dismissed: Bool) {
        self.itemKey = itemKey
        self.left = left
        self.joined = joined
        self.dismissed = dismissed
    }

    /// Something to say: not dismissed and at least one pillar moved.
    public var isShowable: Bool {
        !dismissed && !(left.isEmpty && joined.isEmpty)
    }
}

// MARK: - Band

public enum HealthScoreBand: String, Codable, Sendable {
    case green
    case yellow
    case red
}

public extension HealthScoreBand {
    /// green < yellow < red.
    private var severity: Int {
        switch self {
        case .green: 0
        case .yellow: 1
        case .red: 2
        }
    }

    /// The worse of two bands; a missing one never lightens the other.
    static func worse(_ lhs: HealthScoreBand?, _ rhs: HealthScoreBand?) -> HealthScoreBand? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        return rhs.severity > lhs.severity ? rhs : lhs
    }

    /// The worse of two raw band tokens (`green` / `yellow` / `red`), for the
    /// digest's string bands. An unknown or missing token never lightens the
    /// other; with neither known, `nil`.
    static func worse(raw lhs: String?, _ rhs: String?) -> HealthScoreBand? {
        worse(lhs.flatMap { HealthScoreBand(rawValue: $0.lowercased()) }, rhs.flatMap { HealthScoreBand(rawValue: $0.lowercased()) })
    }

    /// Case-insensitive decode. An unknown token throws so the tolerant
    /// `try?` at the ``HealthScore`` call site maps it to `nil`.
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).lowercased()
        guard let value = HealthScoreBand(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown HealthScoreBand: \(raw)"
            )
        }
        self = value
    }
}

// MARK: - Confidence

/// Coverage-derived confidence in the composite (`deriveCoverage`). Both
/// sub-fields are non-null when the object is present.
public struct HealthScoreConfidence: Codable, Sendable, Hashable {
    /// 0…100 coverage score.
    public let score: Int
    /// Qualitative band — high / medium / low / draft (tolerant).
    public let band: HealthScoreConfidenceBand

    public init(score: Int, band: HealthScoreConfidenceBand) {
        self.score = score
        self.band = band
    }

    private enum CodingKeys: String, CodingKey {
        case score, band
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        score = try c.decode(Int.self, forKey: .score)
        band = try c.decodeIfPresent(HealthScoreConfidenceBand.self, forKey: .band)
            ?? .unknown("")
    }
}

/// `"high" | "medium" | "low" | "draft"` with a forward-compatible arm.
public enum HealthScoreConfidenceBand: Codable, Sendable, Hashable {
    case high
    case medium
    case low
    case draft
    /// Any token this client does not know yet — rendered as "unknown", never
    /// dressed up as one of the known bands.
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue.lowercased() {
        case "high": self = .high
        case "medium": self = .medium
        case "low": self = .low
        case "draft": self = .draft
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .high: "high"
        case .medium: "medium"
        case .low: "low"
        case .draft: "draft"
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

// MARK: - Pillars

/// One row of `healthScore.pillars` on the snapshot (server 1.50,
/// `DashboardScorePillar`). `label` and `reason` arrive in the reader's
/// language and are shown as sent; `reasonCode` is for branching only.
public struct SnapshotScorePillar: Codable, Sendable, Hashable {
    public let id: String
    public let label: String?
    /// The pillar's own 0 to 100 score when it counted.
    public let value: Double?
    /// Why it did not count, worded; `nil` when it counted.
    public let reason: String?
    public let reasonCode: String?
    /// The pillar's share of the score, 0 to 1 (server 1.50, feature
    /// `insights.score-origin`); `nil` when it did not count and in a
    /// snapshot from before the field.
    public let weight: Double?
    /// The pillar's own band (`green`, `yellow`, `red`), resolved on the
    /// server (HealthLog#1629, feature `insights.score-origin`); `nil` when
    /// the pillar did not count, on an older server and in a snapshot cached
    /// before the field. Never worked out from the value here.
    public let band: String?

    public init(
        id: String,
        label: String?,
        value: Double?,
        reason: String?,
        reasonCode: String?,
        weight: Double? = nil,
        band: String? = nil
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.reason = reason
        self.reasonCode = reasonCode
        self.weight = weight
        self.band = band
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, value, reason, reasonCode, weight, band
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        value = try c.decodeIfPresent(Double.self, forKey: .value)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        reasonCode = try c.decodeIfPresent(String.self, forKey: .reasonCode)
        // A weight this client cannot read is no weight, never a lost row.
        weight = try? c.decodeIfPresent(Double.self, forKey: .weight)
        // A band of another shape is no band, never a lost row.
        band = try? c.decodeIfPresent(String.self, forKey: .band)
    }
}

/// **The score pillars (server `SCORE_PILLAR_IDS`).**
///
/// M9 (bughunt 6): the server dropped `FITNESS` in 1.35.2 and its PATCH schema
/// is a closed enum, so offering it earned a 422. The case stays so a cached
/// score that still names it decodes, but it is no longer in ``known``.
///
/// Used for both ``HealthScore/composition`` and ``HealthScore/bandSetter``.
/// Tolerant with an ``unknown(_:)`` arm: the server may grow a ninth pillar,
/// and a single unfamiliar token must not throw away the composition — nor be
/// silently mislabelled as one of the eight we know.
public enum HealthScorePillar: Codable, Sendable, Hashable {
    case bloodPressure
    case glycaemia
    case activity
    case sleep
    case adiposity
    case wellbeing
    case fitness
    case lipids
    /// A pillar id this client does not know yet.
    case unknown(String)

    /// The seven ids the server's catalogue offers, in its registry order —
    /// the order ``HealthScore/composition`` always arrives in.
    public static let known: [HealthScorePillar] = [
        .bloodPressure, .glycaemia, .activity, .sleep,
        .adiposity, .wellbeing, .lipids
    ]

    /// Ids the server still reads back but refuses in a write.
    public static let retired: Set<HealthScorePillar> = [.fitness]

    public init(rawValue: String) {
        switch rawValue {
        case "BLOOD_PRESSURE": self = .bloodPressure
        case "GLYCAEMIA": self = .glycaemia
        case "ACTIVITY": self = .activity
        case "SLEEP": self = .sleep
        case "ADIPOSITY": self = .adiposity
        case "WELLBEING": self = .wellbeing
        case "FITNESS": self = .fitness
        case "LIPIDS": self = .lipids
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .bloodPressure: "BLOOD_PRESSURE"
        case .glycaemia: "GLYCAEMIA"
        case .activity: "ACTIVITY"
        case .sleep: "SLEEP"
        case .adiposity: "ADIPOSITY"
        case .wellbeing: "WELLBEING"
        case .fitness: "FITNESS"
        case .lipids: "LIPIDS"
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

// MARK: - Delta reason

/// **Why the server withheld the week-over-week delta (`ScoreDeltaReason`).**
///
/// Three of these are *measurement artefacts*: the number moved because the
/// way of measuring moved, or because there is not yet enough of a history to
/// compare against. Presenting those as "you changed" would be a lie about the
/// person, so ``isMeasurementArtefact`` marks them and the surfaces say so.
public enum HealthScoreDeltaReason: Codable, Sendable, Hashable {
    /// The server changed how it computes the score; the first delta across
    /// that seam is suppressed on purpose.
    case algorithmChanged
    /// The person changed which pillars count (the stored row's
    /// `configVersion`); the two numbers are not like-for-like either.
    case configChanged
    /// A different set of pillars backed the score than last week — the two
    /// numbers are not like-for-like.
    case compositionChanged
    /// The first window that qualified at all — nothing before it to compare.
    case firstEligibilityWindow
    /// The move was smaller than the score's own noise floor.
    case belowNoiseFloor
    /// No previous window existed.
    case noPreviousWindow
    /// No current score to compare.
    case noCurrentScore
    /// A reason this client does not know yet.
    case unknown(String)

    public init(rawValue: String) {
        switch rawValue {
        case "algorithm_changed": self = .algorithmChanged
        case "config_changed": self = .configChanged
        case "composition_changed": self = .compositionChanged
        case "first_eligibility_window": self = .firstEligibilityWindow
        case "below_noise_floor": self = .belowNoiseFloor
        case "no_previous_window": self = .noPreviousWindow
        case "no_current_score": self = .noCurrentScore
        default: self = .unknown(rawValue)
        }
    }

    public var rawValue: String {
        switch self {
        case .algorithmChanged: "algorithm_changed"
        case .configChanged: "config_changed"
        case .compositionChanged: "composition_changed"
        case .firstEligibilityWindow: "first_eligibility_window"
        case .belowNoiseFloor: "below_noise_floor"
        case .noPreviousWindow: "no_previous_window"
        case .noCurrentScore: "no_current_score"
        case let .unknown(raw): raw
        }
    }

    /// `true` when the missing delta is about the **measurement**, not the
    /// person: the algorithm changed under the number, the person's selection
    /// or the pillar set changed, the first eligible window has no
    /// predecessor, or the move sat inside the noise floor. Surfaces must not narrate these as a change in the
    /// user's health.
    public var isMeasurementArtefact: Bool {
        switch self {
        case .algorithmChanged, .configChanged, .compositionChanged,
             .firstEligibilityWindow, .belowNoiseFloor:
            true
        case .noPreviousWindow, .noCurrentScore, .unknown:
            false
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

// MARK: - Rest Mode

/// **v1.18.1 P4 — the score-payload view of Rest Mode (server-authoritative).**
///
/// A compact, value-free annotation the server attaches when an
/// illness/condition episode is active, so the surface can *frame* the score
/// ("you were resting / recovering during this window") WITHOUT changing it.
/// Never a decrypted note, never a label, never a score adjustment — iOS
/// mirrors it verbatim (annotate-never-mutate).
///
/// The server sends `active: true` or omits the whole object; it never sends
/// `active: false`. Absence means "no Rest Mode", which is why the annotation
/// is an explanation and not a verdict.
///
/// **Defensive decode:** a present-but-shapeless object still resolves (missing
/// `since` stays `nil`, missing `episodeCount` defaults to `0`).
public struct RestModeAnnotation: Codable, Sendable, Hashable {
    /// Whether the account is in Rest Mode right now.
    public let active: Bool
    /// ISO onset of the earliest active episode — a calendar anchor only.
    public let since: Date?
    /// Number of active episodes contributing to Rest Mode. `0` when omitted.
    public let episodeCount: Int

    public init(active: Bool, since: Date?, episodeCount: Int) {
        self.active = active
        self.since = since
        self.episodeCount = episodeCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        active = (try? c.decode(Bool.self, forKey: .active)) ?? false
        since = try? c.decodeIfPresent(Date.self, forKey: .since)
        episodeCount = (try? c.decode(Int.self, forKey: .episodeCount)) ?? 0
    }

    enum CodingKeys: String, CodingKey {
        case active
        case since
        case episodeCount
    }
}

// MARK: - Tension Verdict

/// The readiness contributors that pull the score both ways (snapshot
/// `healthScore.tension`). Keys are the readiness contributor keys
/// (`rhr`, `hrv`, `sleep`, `respiratory`, `mood`), mapped to labels by the
/// surface, which leaves out a key it cannot name.
public struct HealthScoreTension: Codable, Sendable, Hashable {
    public let band: String?
    public let positive: [String]
    public let negative: [String]

    public init(band: String? = nil, positive: [String], negative: [String]) {
        self.band = band
        self.positive = positive
        self.negative = negative
    }

    /// The line is shown only with a real disagreement on both sides, as on
    /// the web panel.
    public var isShown: Bool {
        !positive.isEmpty && !negative.isEmpty
    }
}
