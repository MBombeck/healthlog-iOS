import Foundation

/// Wire-form mirror of `GET /api/daily/digest` → the **`DailyDigest`** DTO
/// (server `src/lib/daily/digest.ts`, OpenAPI `DailyDigest` /
/// `DailyPriorityItem`).
///
/// **The one data spine of the daily-value system.** The server assembles it
/// from ALREADY-CACHED data (the nightly briefing lifted read-only from
/// `User.insightsCachedText`, the dashboard-snapshot health-score / meds-today /
/// sleep-freshness, plus two light deterministic reads). No AI/provider call is
/// reachable from this path. iOS **renders it verbatim** — it NEVER recomputes
/// the score, band, delta, or the rail, and NEVER warms an AI surface on mount.
///
/// **Tolerant decode (server-drift safe).** Every field decodes through
/// `decodeIfPresent` with a sane floor, and `worthALook` decodes *lossily* — a
/// single malformed rail item is skipped rather than nuking the whole hero — so
/// a newer server that adds a rail `kind` or a field iOS doesn't yet model still
/// paints the read + the items it understands. `kind` / `status` / `tone` /
/// `phase` are carried as raw strings and mapped to closed enums only at render
/// time, so an unknown token degrades to "no icon / no wash" instead of a
/// decode failure.
public struct DailyDigest: Codable, Sendable, Equatable {
    /// ISO-8601 instant the digest was read (carried as a string — the hero
    /// never renders it, so no Date coupling / formatter is introduced).
    public let generatedAt: String
    /// Freshness lifecycle — `"final"` once last night's sleep is in, else
    /// `"provisional"`. Raw string; unknown tokens read as provisional.
    public let phase: String
    /// Honest-degradation flag: sleep tracked but last night not yet recorded.
    public let sleepPending: Bool
    /// Health score + band + week-over-week delta; `nil` when none — zero
    /// available inputs. The hero then renders NO ring at all (25-02,
    /// E-2026-08-29 #2: no provisional face, no explainer), never a zero.
    public let score: Score?
    /// The clinical-priority top signal, lifted from the cached briefing.
    public let topSignal: TopSignal?
    /// First sentence of the cached briefing paragraph; `nil` when absent.
    public let briefingLead: String?
    /// The push / lock-screen line (cached-AI lead with a deterministic floor).
    /// NOT rendered by the hero directly — it is the fallback for `lead`.
    public let line: String
    /// Bounded 0–3 rail items, never padded (defensively re-bounded in `rail`).
    public let worthALook: [DailyPriorityItem]
    /// **The three AI capabilities the digest carries text
    /// or a card for** (server v1.39, required there): `briefing` (the lead and
    /// the top signal), `coach` (the Coach check-in card) and `reactionLines`.
    /// `nil` on an older server — then nothing is masked. Everything else in the
    /// digest is data and renders whatever this says.
    public let ai: DigestAI?
    /// **v1.40 `lead`** — the Today lead the server resolved (reaction line,
    /// briefing sentence or a deterministic signal sentence). `nil` when the
    /// field is absent OR null; ``deliversLead`` tells the two apart.
    public let resolvedLead: Lead?
    /// `true` when the body carried the `lead` key at all (v1.40 and later).
    public let deliversLead: Bool
    /// **v1.40.3 `signalLine`** — the muted line under the lead, decided on the
    /// server: the top signal minus what the lead already says. `nil` when the
    /// field is absent OR null; ``deliversSignalLine`` tells the two apart.
    public let signalLine: SignalLine?
    /// `true` when the body carried the `signalLine` key at all (v1.40.3 and
    /// later). A null value then means "no line", never "build one yourself".
    public let deliversSignalLine: Bool
    /// **v1.40 `today`** — up to five facts about the day. Decoded tolerantly
    /// and carried for later surfaces; the hero does not render them (1.2).
    public let today: [TodayFact]
    /// **v1.40 `restMode`** — present while an illness episode is active.
    /// Decoded tolerantly; no surface in 1.2.
    public let restMode: RestMode?
    /// **#176 (v1.48) `languages`** — which language the texts are in.
    /// `nil` on an older server: then every text renders as sent.
    public let languages: TextLanguages?
    /// **Server 1.50 (#203) `asks`** — what the start page asks of the
    /// person today, resolved and ordered on the server; empty on most days,
    /// and on a server without ``ServerFeatureKey/dailyAsks``. Shown as
    /// delivered, never sorted or folded here.
    public let asks: [DailyAsk]

    /// v1.40 — the resolved Today lead. `source` is carried raw
    /// (`reaction` / `briefing` / `signal`).
    public struct Lead: Codable, Sendable, Equatable {
        public let text: String
        public let source: String
        /// #176 (v1.48) — the language the text is in; `nil` for a text older
        /// than v1.48 or from an older server.
        public let language: String?

        public init(text: String, source: String, language: String? = nil) {
            self.text = text
            self.source = source
            self.language = language
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // HealthLog#1761 — a lead taken from the briefing drops the
            // coach's evidence block like the briefing itself.
            text = try AIEvidenceBlock.stripped(c.decodeIfPresent(String.self, forKey: .text) ?? "")
            source = try c.decodeIfPresent(String.self, forKey: .source) ?? ""
            language = try? c.decodeIfPresent(String.self, forKey: .language)
        }
    }

    /// v1.40.3 — the line under the lead. Both parts arrive pre-formatted and
    /// are rendered verbatim; `headline` is null when the lead already talks
    /// about the signal's metric, so only the delta stands.
    public struct SignalLine: Codable, Sendable, Equatable {
        public let headline: String?
        public let delta: String?
        /// #176 (v1.48) — the language of the line; `nil` when unknown.
        public let language: String?

        public init(headline: String?, delta: String?, language: String? = nil) {
            self.headline = headline
            self.delta = delta
            self.language = language
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            headline = try? c.decodeIfPresent(String.self, forKey: .headline)
            delta = try? c.decodeIfPresent(String.self, forKey: .delta)
            language = try? c.decodeIfPresent(String.self, forKey: .language)
        }
    }

    /// v1.40 — one statement about the day (`DailyTodayFact`). `kind` is raw,
    /// so a kind iOS does not know yet still decodes.
    public struct TodayFact: Codable, Sendable, Equatable {
        public let kind: String
        public let label: String
        public let value: String
        public let href: String?
        public let moduleKey: String?

        public init(kind: String, label: String, value: String, href: String?, moduleKey: String?) {
            self.kind = kind
            self.label = label
            self.value = value
            self.href = href
            self.moduleKey = moduleKey
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
            label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
            value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
            href = try? c.decodeIfPresent(String.self, forKey: .href)
            moduleKey = try? c.decodeIfPresent(String.self, forKey: .moduleKey)
        }
    }

    /// v1.40 — Rest Mode, the 1-based day of the illness episode.
    public struct RestMode: Codable, Sendable, Equatable {
        public let day: Int

        public init(day: Int) {
            self.day = day
        }
    }

    /// The digest's `ai` block. Each member is optional so a partial or
    /// malformed block masks only what it can prove unavailable.
    public struct DigestAI: Codable, Sendable, Equatable {
        public let briefing: AICapabilityState?
        public let coach: AICapabilityState?
        public let reactionLines: AICapabilityState?

        public init(
            briefing: AICapabilityState? = nil,
            coach: AICapabilityState? = nil,
            reactionLines: AICapabilityState? = nil
        ) {
            self.briefing = briefing
            self.coach = coach
            self.reactionLines = reactionLines
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            briefing = try? c.decodeIfPresent(AICapabilityState.self, forKey: .briefing)
            coach = try? c.decodeIfPresent(AICapabilityState.self, forKey: .coach)
            reactionLines = try? c.decodeIfPresent(AICapabilityState.self, forKey: .reactionLines)
        }
    }

    /// The health score envelope. `band` is a `"green" | "yellow" | "red"`
    /// token (server-authoritative) mapped to the monochrome ring's cap-dot
    /// signal at render time; `delta` is the week-over-week numeric delta.
    public struct Score: Codable, Sendable, Equatable {
        public let value: Double
        public let band: String
        public let delta: Double?
        /// **v1.35.0 — the server-resolved "this composition was chosen" flag**,
        /// carried straight through from the snapshot's health-score block. The
        /// hero shows the number on its own, so it is the surface that has to
        /// say where the number's composition came from.
        ///
        /// Optional, and absence is not `false`: an older server or an older
        /// cached digest simply never said, and an untold flag must not be
        /// painted as a claim about the account.
        public let configured: Bool?
        /// **v1.40.2** — whole weeks the score has held where it is; `nil`
        /// when it has not held for two weeks (or on an older server).
        /// Decoded tolerantly; not rendered in 1.2.
        public let steadyWeeks: Int?
        /// **v1.40.2** — `true` when ``steadyWeeks`` is a lower bound.
        public let steadyAtLeast: Bool?
        /// **Server 1.50 (HealthLog#1562)** — the pillar in a worse band than
        /// the score (raw pillar id, as the snapshot's `bandSetter`); `nil`
        /// without one and on a 1.49 server or an older cached digest.
        public let bandSetter: String?
        /// **Server 1.50** — that pillar's own band, `yellow` or `red`.
        public let bandSetterBand: String?
        /// **Server 1.50** — the line naming that pillar, worded by the server
        /// in the response language. Shown under the ring wherever it stands.
        public let bandSetterLine: String?
        /// **Server 1.50 (#203, HealthLog#1575)** — the band of the number
        /// alone; `nil` on an older server or a cached digest.
        public let numberBand: String?
        /// **Server 1.50 (#203)** — the score's name for a one-line slot,
        /// worded by the server; `nil` leaves the full glossary name.
        public let shortLabel: String?

        public init(
            value: Double,
            band: String,
            delta: Double?,
            configured: Bool? = nil,
            steadyWeeks: Int? = nil,
            steadyAtLeast: Bool? = nil,
            bandSetter: String? = nil,
            bandSetterBand: String? = nil,
            bandSetterLine: String? = nil,
            numberBand: String? = nil,
            shortLabel: String? = nil
        ) {
            self.value = value
            self.band = band
            self.delta = delta
            self.configured = configured
            self.steadyWeeks = steadyWeeks
            self.steadyAtLeast = steadyAtLeast
            self.bandSetter = bandSetter
            self.bandSetterBand = bandSetterBand
            self.bandSetterLine = bandSetterLine
            self.numberBand = numberBand
            self.shortLabel = shortLabel
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            value = try c.decodeIfPresent(Double.self, forKey: .value) ?? 0
            band = try c.decodeIfPresent(String.self, forKey: .band) ?? ""
            delta = try c.decodeIfPresent(Double.self, forKey: .delta)
            configured = try? c.decodeIfPresent(Bool.self, forKey: .configured)
            steadyWeeks = try? c.decodeIfPresent(Int.self, forKey: .steadyWeeks)
            steadyAtLeast = try? c.decodeIfPresent(Bool.self, forKey: .steadyAtLeast)
            bandSetter = try? c.decodeIfPresent(String.self, forKey: .bandSetter)
            bandSetterBand = try? c.decodeIfPresent(String.self, forKey: .bandSetterBand)
            bandSetterLine = (try? c.decodeIfPresent(String.self, forKey: .bandSetterLine))
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            numberBand = try? c.decodeIfPresent(String.self, forKey: .numberBand)
            shortLabel = (try? c.decodeIfPresent(String.self, forKey: .shortLabel)).flatMap { $0.isEmpty ? nil : $0 }
        }

        /// The band of the ring and its word where ``bandSetterLine`` stands
        /// under them (as on the web): ``numberBand``, else ``band``.
        public var ringBand: HealthScoreBand? {
            HealthScoreBand.worse(raw: numberBand, nil) ?? HealthScoreBand.worse(raw: band, nil)
        }

        /// The band any colour or word about the day reads: the worse of
        /// ``band`` and ``bandSetterBand`` (server 1.50). A 1.49 digest has no
        /// setter band, so this is ``band`` as before; `nil` for no known band.
        public var dayBand: HealthScoreBand? {
            HealthScoreBand.worse(raw: band, bandSetterBand)
        }

        /// See ``HealthScore/runsOnChosenComposition`` — same gate, same reason.
        public var runsOnChosenComposition: Bool {
            configured == true
        }
    }

    /// The top signal. `delta` is a PRE-FORMATTED string ("+3", "−2 bpm") —
    /// rendered verbatim, never parsed.
    public struct TopSignal: Codable, Sendable, Equatable {
        public let sourceMetric: String
        public let tone: String
        public let headline: String
        public let nudge: String
        public let delta: String?

        public init(sourceMetric: String, tone: String, headline: String, nudge: String, delta: String?) {
            self.sourceMetric = sourceMetric
            self.tone = tone
            self.headline = headline
            self.nudge = nudge
            self.delta = delta
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sourceMetric = try c.decodeIfPresent(String.self, forKey: .sourceMetric) ?? ""
            tone = try c.decodeIfPresent(String.self, forKey: .tone) ?? "info"
            headline = try c.decodeIfPresent(String.self, forKey: .headline) ?? ""
            nudge = try c.decodeIfPresent(String.self, forKey: .nudge) ?? ""
            delta = try c.decodeIfPresent(String.self, forKey: .delta)
        }
    }

    public init(
        generatedAt: String,
        phase: String,
        sleepPending: Bool,
        score: Score?,
        topSignal: TopSignal?,
        briefingLead: String?,
        line: String,
        worthALook: [DailyPriorityItem],
        ai: DigestAI? = nil,
        lead: Delivered<Lead> = .absent,
        signalLine: Delivered<SignalLine> = .absent,
        today: [TodayFact] = [],
        restMode: RestMode? = nil,
        languages: TextLanguages? = nil,
        asks: [DailyAsk] = []
    ) {
        self.generatedAt = generatedAt
        self.phase = phase
        self.sleepPending = sleepPending
        self.score = score
        self.topSignal = topSignal
        self.briefingLead = briefingLead
        self.line = line
        self.worthALook = worthALook
        self.ai = ai
        resolvedLead = lead.value
        deliversLead = lead.isDelivered
        self.signalLine = signalLine.value
        deliversSignalLine = signalLine.isDelivered
        self.today = today
        self.restMode = restMode
        self.languages = languages
        self.asks = asks
    }

    /// A field a newer server always sends (possibly as null) and an older one
    /// never does. Only the init uses it; the digest stores value + flag.
    public enum Delivered<Value: Sendable & Equatable>: Sendable, Equatable {
        case absent
        case delivered(Value?)

        var isDelivered: Bool {
            if case .delivered = self { return true }
            return false
        }

        var value: Value? {
            if case let .delivered(value) = self { return value }
            return nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case generatedAt, phase, sleepPending, score, topSignal, briefingLead, line, worthALook, ai
        case lead, signalLine, today, restMode, languages, asks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try c.decodeIfPresent(String.self, forKey: .generatedAt) ?? ""
        phase = try c.decodeIfPresent(String.self, forKey: .phase) ?? "provisional"
        sleepPending = try c.decodeIfPresent(Bool.self, forKey: .sleepPending) ?? false
        score = try c.decodeIfPresent(Score.self, forKey: .score)
        topSignal = try c.decodeIfPresent(TopSignal.self, forKey: .topSignal)
        briefingLead = try c.decodeIfPresent(String.self, forKey: .briefingLead)
        line = try c.decodeIfPresent(String.self, forKey: .line) ?? ""
        worthALook = try c.decodeLossyArray(DailyPriorityItem.self, forKey: .worthALook)
        ai = try? c.decodeIfPresent(DigestAI.self, forKey: .ai)
        // v1.40 / v1.40.3 — additive fields, all tolerant: a malformed value
        // reads as absent and never fails the hero.
        deliversLead = c.contains(.lead)
        resolvedLead = try? c.decodeIfPresent(Lead.self, forKey: .lead)
        deliversSignalLine = c.contains(.signalLine)
        signalLine = try? c.decodeIfPresent(SignalLine.self, forKey: .signalLine)
        today = (try? c.decodeLossyArray(TodayFact.self, forKey: .today)) ?? []
        restMode = try? c.decodeIfPresent(RestMode.self, forKey: .restMode)
        languages = try? c.decodeIfPresent(TextLanguages.self, forKey: .languages)
        asks = (try? c.decodeLossyArray(DailyAsk.self, forKey: .asks)) ?? []
    }

    /// Written by hand so a delivered null survives a round trip as null
    /// (a synthesized encoder would drop the key and turn it into "absent").
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(generatedAt, forKey: .generatedAt)
        try c.encode(phase, forKey: .phase)
        try c.encode(sleepPending, forKey: .sleepPending)
        try c.encodeIfPresent(score, forKey: .score)
        try c.encodeIfPresent(topSignal, forKey: .topSignal)
        try c.encodeIfPresent(briefingLead, forKey: .briefingLead)
        try c.encode(line, forKey: .line)
        try c.encode(worthALook, forKey: .worthALook)
        try c.encodeIfPresent(ai, forKey: .ai)
        if deliversLead {
            try c.encode(resolvedLead, forKey: .lead)
        }
        if deliversSignalLine {
            try c.encode(signalLine, forKey: .signalLine)
        }
        try c.encode(today, forKey: .today)
        try c.encodeIfPresent(restMode, forKey: .restMode)
        try c.encodeIfPresent(languages, forKey: .languages)
        if !asks.isEmpty {
            try c.encode(asks, forKey: .asks)
        }
    }
}

// MARK: - Render-time derivations (never mutate the server payload)

public extension DailyDigest {
    /// §2.4 freshness — `true` while the day is still provisional.
    var isProvisional: Bool {
        phase != "final"
    }

    /// Whether model-written briefing text (the lead and the top
    /// signal) may be shown. The server already nulls both while `briefing` is
    /// unavailable; this keeps a body that says otherwise from painting them.
    var showsBriefingText: Bool {
        ai?.briefing?.isAvailable ?? true
    }

    /// The briefing lead is the warmest read; the deterministic `line` is the
    /// floor a keyless self-hoster still gets. Prefer the lead for the hero.
    ///
    /// **1.2 (v1.40)** — a server that resolves the lead itself (`lead.text`)
    /// is rendered as delivered. An older server without the field, or a null
    /// lead, keeps the previous chain.
    ///
    /// **#176 (v1.48)** — a text in another language than the interface is
    /// passed over: the resolved lead by its `language`, the briefing lead by
    /// `languages.briefing`, the line by `languages.response`. When none is
    /// left the app says its own sentence (``ownLeadFallback``). A text whose
    /// language is not stated (older server, text older than v1.48) renders
    /// as before.
    var lead: String {
        lead(for: .current)
    }

    /// The server-resolved lead, unless it is empty or model text whose
    /// capability the same body says is unavailable (the server nulls it
    /// then; this covers a body that says otherwise).
    var admittedResolvedLead: Lead? {
        guard let resolvedLead, !resolvedLead.text.isEmpty else { return nil }
        switch resolvedLead.source {
        case "briefing": return showsBriefingText ? resolvedLead : nil
        case "reaction": return (ai?.reactionLines?.isAvailable ?? true) ? resolvedLead : nil
        default: return resolvedLead
        }
    }

    /// **1.2 (#121, v1.40.3)** — the muted line under the lead. A server that
    /// sends `signalLine` decided it: rendered as delivered, null means no
    /// line. Only a body without the field (an older server) falls back to
    /// building the line from ``visibleTopSignal`` (headline + delta). `nil`
    /// means the hero shows no line.
    ///
    /// **#176 (v1.48)** — a line in another language than the interface is
    /// left out; the app has no wording of its own for a server signal.
    var signalText: String? {
        signalText(for: .current)
    }

    /// `headline` and `delta`, either one alone, verbatim; joined with a comma
    /// (the visible punctuation gate rules out the web's middle dot).
    static func joinSignal(headline: String?, delta: String?) -> String? {
        let parts = [headline, delta].compactMap { part -> String? in
            guard let part, !part.isEmpty else { return nil }
            return part
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// True when a cached briefing actually backs the lead (drives the
    /// "read the full briefing" affordance).
    var hasBriefingLead: Bool {
        guard showsBriefingText, let briefingLead else { return false }
        return !briefingLead.isEmpty
    }

    /// The top signal, or `nil` while the `briefing` capability is unavailable
    /// (it is lifted from the briefing).
    var visibleTopSignal: TopSignal? {
        showsBriefingText ? topSignal : nil
    }

    /// Calm degrade (plan §3): a genuinely empty account — no score, no rail
    /// items, no cached briefing lead — surfaces NOTHING. The tile strip below
    /// carries its own "add your first reading" empty state.
    var isEmptyDegrade: Bool {
        score == nil && worthALook.isEmpty && !hasBriefingLead
    }

    /// Defensive re-bound of the rail to the documented 0–3 ceiling — the
    /// server never pads past it, but the hero never renders a fourth card.
    ///
    /// The Coach check-in card opens the Coach, so it is dropped
    /// while the digest says `coach` is unavailable (the server does not build
    /// it then; this covers a body that still carries one).
    var rail: [DailyPriorityItem] {
        let coachAvailable = ai?.coach?.isAvailable ?? true
        let admitted = worthALook.filter { coachAvailable || $0.kindToken != .coachCheckin }
        return Array(admitted.prefix(3))
    }
}

// MARK: - Priority item

/// One "worth a look" rail item — the single model every daily-value consumer
/// renders through the priority card. `title` / `body` arrive ALREADY LOCALIZED
/// from the server; only the action `labelKey`s resolve client-side.
public struct DailyPriorityItem: Codable, Sendable, Equatable {
    /// Closed rail-item kind, carried raw (mapped to `Kind` at render time).
    public let kind: String
    /// Stable dismiss identity, namespaced `<kind>:…`. Present ONLY on the
    /// observational kinds (milestone / ecg_new_recording / tension_window /
    /// same_time_baseline — the OpenAPI note that lists only the first three is
    /// stale, `priority-item.ts:60-65` carries four).
    public let itemKey: String?
    /// Localized headline (resolved server-side).
    public let title: String
    /// Grounded one-liner, plain text (resolved server-side).
    public let body: String?
    /// Semantic status wash — meaning, not decoration.
    public let status: String?
    /// 1–3 one-tap actions.
    public let actions: [Action]
    /// Provenance of the gate that admitted the item.
    public let moduleKey: String?

    /// One tappable action. `href` is the web deep-link (mapped to a native
    /// route by intent); `labelKey` resolves against the iOS string catalog.
    public struct Action: Codable, Sendable, Equatable {
        public let labelKey: String
        public let intent: String
        public let href: String?

        public init(labelKey: String, intent: String, href: String?) {
            self.labelKey = labelKey
            self.intent = intent
            self.href = href
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            labelKey = try c.decodeIfPresent(String.self, forKey: .labelKey) ?? ""
            intent = try c.decodeIfPresent(String.self, forKey: .intent) ?? ""
            href = try c.decodeIfPresent(String.self, forKey: .href)
        }
    }

    public init(
        kind: String,
        itemKey: String?,
        title: String,
        body: String?,
        status: String?,
        actions: [Action],
        moduleKey: String?
    ) {
        self.kind = kind
        self.itemKey = itemKey
        self.title = title
        self.body = body
        self.status = status
        self.actions = actions
        self.moduleKey = moduleKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        itemKey = try c.decodeIfPresent(String.self, forKey: .itemKey)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        actions = try c.decodeLossyArray(Action.self, forKey: .actions)
        moduleKey = try c.decodeIfPresent(String.self, forKey: .moduleKey)
    }
}

public extension DailyPriorityItem {
    /// The closed rail-item kind — `nil` for a token iOS doesn't yet model
    /// (renders without a leading icon rather than failing).
    enum Kind: String, Sendable {
        case coachCheckin = "coach_checkin"
        case doseWindow = "dose_window"
        case preventiveCare = "preventive_care"
        case syncIssue = "sync_issue"
        case milestone
        case ecgNewRecording = "ecg_new_recording"
        case tensionWindow = "tension_window"
        /// CU-30 / C5 (server v1.34.0) — today's cumulative total against the
        /// operator's own typical standing at the SAME hour of day. Emitted for
        /// steps only, and only when the day is OUTSIDE the typical band
        /// (`digest.ts:581-606`). **No number crosses the wire on this card** —
        /// `title`/`body` arrive with the figures already baked in and
        /// localized; the derived endpoint is where the numbers live.
        case sameTimeBaseline = "same_time_baseline"
        /// N4 (bughunt 6): an appointment today or soon (`digest.ts`
        /// `buildUpcomingVisitItems`).
        case upcomingVisit = "upcoming_visit"
    }

    /// The semantic status wash — `nil` for an unknown token (no wash).
    enum Status: String, Sendable {
        case success, warning, info, destructive
    }

    var kindToken: Kind? {
        Kind(rawValue: kind)
    }

    var statusToken: Status? {
        status.flatMap(Status.init(rawValue:))
    }

    /// Dismiss is offered ONLY on the observational kinds, and only once the
    /// server has stamped an `itemKey` — the actionable kinds never carry one.
    ///
    /// `same_time_baseline` is the fourth dismissible kind
    /// (`priority-item.ts:60-65`). Its key is
    /// `same_time_baseline:<YYYY-MM-DD>:<MeasurementType>` and deliberately
    /// carries NO hour: the card's figures move through the day, and an hourly
    /// key would undo a dismissal every hour. Dismissing it means "not today".
    var isDismissible: Bool {
        guard let itemKey, !itemKey.isEmpty else { return false }
        switch kindToken {
        case .milestone, .ecgNewRecording, .tensionWindow, .sameTimeBaseline: return true
        default: return false
        }
    }

    /// Bounded to 3 (defence-in-depth; the server already caps at 3).
    var boundedActions: [Action] {
        Array(actions.prefix(3))
    }
}
