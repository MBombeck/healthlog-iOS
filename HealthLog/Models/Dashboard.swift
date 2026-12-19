import Foundation

/// v0150 nav-scroll RCA (Bug 3): `Equatable` so `DashboardStore` can DEDUP a
/// summary reassignment. The SWR `.cached` → `.fresh` emit pair on every
/// foreground revalidate previously reassigned `summary` even when the value was
/// byte-identical, rebuilding the whole `if let summary` dashboard subtree (Highlight
/// card / compliance ring / metrics grid + the empty-tile policy re-eval) on every
/// return to Home → a top-of-stack height churn under the restored scroll offset,
/// felt as "springt hoch". Equality lets the store skip the no-op assignment.
public struct DashboardSummary: Codable, Sendable, Equatable {
    public let greeting: Greeting
    // The `streak: StreakBadge?` field was decoded + plumbed
    // through two `DashboardStore` reducers but NEVER rendered by any view
    // (dead carry-through, consistent with the "no dashboard streak
    // gamification" decision — MEMORY: operator flagged streak counters as
    // "too much"). Dropped from the model + the construction sites. The server
    // still emits a `streak` key for the web client; the synthesized `Codable`
    // here simply IGNORES that unknown key on decode (no `CodingKeys` entry for
    // it), so the dashboard keeps decoding cleanly — removal is graceful, not a
    // decode break.
    public let compliance: ComplianceSnapshot
    public let highlightInsight: Insight?
    public let metrics: [DashboardMetric]
    /// Server liefert `lastUpdated` heute immer (`now.toISOString()`), aber wir
    /// modellieren es trotzdem optional — sobald ein Caching-Layer mal `null`
    /// zurückgibt, bricht sonst das ganze Dashboard-Decoding (W2a-A2 Audit §9.5).
    public let lastUpdated: Date?
}

public extension DashboardSummary {
    private enum CodingKeys: String, CodingKey {
        case greeting, compliance, highlightInsight, metrics, lastUpdated
    }

    /// Element-tolerant metrics decode. The summary route may emit tile kinds
    /// iOS does not model. `MetricKind` is a closed enum, so a strict
    /// per-element decode would reject the WHOLE `metrics` array on one
    /// unmodelled raw value and the entire summary would fail to decode. Each
    /// tile is decoded lossily and un-modellable ones are dropped, mirroring
    /// ``DashboardScoreRing/SkipUnknown``. Order is preserved for the survivors.
    /// (Memberwise init stays available because this lives in an extension.)
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            greeting: c.decode(Greeting.self, forKey: .greeting),
            compliance: c.decode(ComplianceSnapshot.self, forKey: .compliance),
            highlightInsight: c.decodeIfPresent(Insight.self, forKey: .highlightInsight),
            metrics: c.decode([DashboardMetric.SkipUnknown].self, forKey: .metrics)
                .compactMap(\.metric),
            lastUpdated: c.decodeIfPresent(Date.self, forKey: .lastUpdated)
        )
    }
}

public extension DashboardMetric {
    /// Lossy per-element wrapper: a tile whose `kind` is outside this client's
    /// closed ``MetricKind`` set (a future server kind such as `mood`/`bmi`
    /// pre-7.3) decodes to `nil` and is dropped, so one unknown kind never throws
    /// away the whole `metrics` array.
    struct SkipUnknown: Decodable, Sendable {
        public let metric: DashboardMetric?

        public init(from decoder: Decoder) throws {
            metric = try? DashboardMetric(from: decoder)
        }
    }
}

public struct Greeting: Codable, Sendable, Equatable {
    public let salutation: String
    public let date: Date
}

public struct ComplianceSnapshot: Codable, Sendable, Equatable {
    public let scheduledToday: Int
    public let takenToday: Int

    public init(scheduledToday: Int, takenToday: Int) {
        self.scheduledToday = scheduledToday
        self.takenToday = takenToday
    }

    /// When nothing is scheduled today the previous return of
    /// `1.0` (interpreted as 100%) was misleading — the ring filled to a
    /// full circle even when the operator had no meds queued at all.
    /// New contract: an empty schedule maps to `0` so renderers can detect
    /// the no-data case via `hasSchedule` and render "—" instead of "100%".
    public var ratio: Double {
        scheduledToday == 0 ? 0 : Double(takenToday) / Double(scheduledToday)
    }

    /// `true` when the server delivered at least one scheduled intake for
    /// today. Renderers use this to distinguish "nothing scheduled" from
    /// "all taken" (both produce `takenToday == scheduledToday` historically).
    public var hasSchedule: Bool {
        scheduledToday > 0
    }

    /// **Audit H2.** Fully-framed VoiceOver label for the dashboard
    /// compliance ring. The ring otherwise combines to the bare value
    /// ("4 / 6") with no context. Extracted here (over `String(localized:)`
    /// inline in the View) so the EN/DE wiring is unit-testable without a
    /// SwiftUI host.
    public var ringAccessibilityLabel: String {
        guard hasSchedule else {
            return String(localized: "Medication compliance today: nothing scheduled")
        }
        return String(
            localized: "Medication compliance today, \(takenToday) of \(scheduledToday) taken"
        )
    }
}

public struct DashboardMetric: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let kind: MetricKind
    /// Resolved display title. **W-SERVER-SYNC (server v1.5.5):** the server's
    /// `MetricCard` switched from a translated `title` literal to an i18n
    /// `titleKey` (e.g. `dashboard.metric.title.weight`). The decoder below is
    /// tolerant of both shapes — it prefers `titleKey` (resolved against the
    /// app's `Localizable.xcstrings` via `String(localized:)`), and falls back
    /// to a legacy `title` string when the key is absent, so neither deploy
    /// order breaks the dashboard.
    ///
    /// The two catalogue namespaces the server addresses this way are
    /// `dashboard.metric.title.` and `dashboard.metric.unit.` — they are built
    /// at runtime and never appear as literals, so `scripts/check-strings.sh`
    /// carries both as `dynamicKeyPrefixes` and anchors them on this comment
    /// (UI-Standard R18/E8).
    public let title: String
    /// Nullable im Server-Schema (`MetricCard`, src/app/api/dashboard/summary/
    /// route.ts:25-47): wenn der User noch nie eine Messung dieses Typs hatte,
    /// liefert der Server `null`. Früher non-optional → ganzes Dashboard-Decode
    /// brach beim ersten neuen User (W2a-A2 Audit §2.3).
    public let latestValue: Double?
    public let secondaryValue: Double? // BP diastolic
    /// Resolved display unit. Same tolerant `unitKey` → legacy `unit` decode
    /// path as ``title`` (server v1.5.5 sends `unitKey`).
    public let unit: String
    public let trend: TrendIndicator
    public let sparkline: [Double]
    public let updatedAt: Date?
    /// #135 (server v1.43) — the verdict applied to this card's `trend`:
    /// colour the arrow from this. `nil` on an older server (no colour change).
    public let trendSentiment: TrendSentiment?
    /// Which way a change of this metric counts for this person.
    public let direction: TrendVerdict?
    /// **#176 (server v1.48)** — the window behind ``trend``: `30` when the
    /// arrow compares this month's mean with last month's (the rule of the
    /// metric page's `/api/analytics/range?range=30d`), `nil` when it is the
    /// first-to-last direction over the sparkline (mood, BMI, a card without
    /// a previous month). ``deliversTrendWindow`` tells a null from an older
    /// server that never sends the field.
    public let trendWindowDays: Int?
    /// `true` when the card carried the `trendWindowDays` key at all.
    public let deliversTrendWindow: Bool
    /// The server's catalogue keys behind ``title`` and ``unit``,
    /// kept so the SWR round-trip stores the KEY and resolves it again on the
    /// way back. It used to store the resolved text only, so a cached summary
    /// answered in the language of the day it was fetched, for the rest of that
    /// day and offline, after the person switched the app's language.
    let titleKey: String?
    let unitKey: String?
    /// **#242 (server 1.51)** — on the pulse card only: the statistic it
    /// carries, `.restingHeartRate` or `.pulse` (`pulseMeasure`). `nil` when
    /// the server sent no field or a name this build does not know; the card
    /// is then the raw pulse (``PulseMeasureRule/shownKind(of:)``).
    public let pulseMeasure: MetricKind?

    public init(
        id: String,
        kind: MetricKind,
        title: String,
        latestValue: Double?,
        secondaryValue: Double?,
        unit: String,
        trend: TrendIndicator,
        sparkline: [Double],
        updatedAt: Date?,
        trendSentiment: TrendSentiment? = nil,
        direction: TrendVerdict? = nil,
        titleKey: String? = nil,
        unitKey: String? = nil,
        trendWindow: DailyDigest.Delivered<Int> = .absent,
        pulseMeasure: MetricKind? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.latestValue = latestValue
        self.secondaryValue = secondaryValue
        self.unit = unit
        self.trend = trend
        self.sparkline = sparkline
        self.updatedAt = updatedAt
        self.trendSentiment = trendSentiment
        self.direction = direction
        self.titleKey = titleKey
        self.unitKey = unitKey
        trendWindowDays = trendWindow.value
        deliversTrendWindow = trendWindow.isDelivered
        self.pulseMeasure = pulseMeasure
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, titleKey, latestValue, secondaryValue, unit, unitKey, trend, sparkline, updatedAt
        case trendSentiment, direction, trendWindowDays, pulseMeasure
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try Self.decodeKind(from: c)
        // v0.14 / v1.11.5 — SLEEP is a plain passthrough now. The dashboard
        // summary route emits sleep as the per-NIGHT TIME-ASLEEP total ALREADY
        // IN HOURS (float, e.g. 7.2) with an explicit `unit: "h"`
        // (`src/app/api/dashboard/summary/route.ts` — `latestValue: toHours(
        // night.asleepMinutes)`, `unit: "h"`, sparkline = trailing nights'
        // asleep hours). The earlier ÷60 assumed raw minutes and is
        // now WRONG — it would shrink a real 7.2 h night to 0.12 h. We read the
        // hours value verbatim, so the tile agrees with the list path
        // (`MeasurementDTO.sleepHours`) and the series route, which also send
        // the per-night total in the same hours unit. No ×60 re-encode hack
        // either: encode is a straight inverse, so the SWR cache round-trip is
        // the identity.
        latestValue = try c.decodeIfPresent(Double.self, forKey: .latestValue)
        secondaryValue = try c.decodeIfPresent(Double.self, forKey: .secondaryValue)
        trend = try c.decode(TrendIndicator.self, forKey: .trend)
        sparkline = try c.decodeIfPresent([Double].self, forKey: .sparkline) ?? []
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        // Additive v1.43 fields; an unreadable block is "not sent".
        trendSentiment = try? c.decodeIfPresent(TrendSentiment.self, forKey: .trendSentiment)
        direction = try? c.decodeIfPresent(TrendVerdict.self, forKey: .direction)
        // #176 (v1.48) — additive; an unreadable value reads as null.
        deliversTrendWindow = c.contains(.trendWindowDays)
        trendWindowDays = (try? c.decodeIfPresent(Int.self, forKey: .trendWindowDays)).flatMap { $0 }
        titleKey = try c.decodeIfPresent(String.self, forKey: .titleKey)
        unitKey = try c.decodeIfPresent(String.self, forKey: .unitKey)
        // #242 (v1.51) — additive and lenient: no field, `null` or a name
        // this build does not know all read as the raw pulse.
        pulseMeasure = (try? c.decodeIfPresent(String.self, forKey: .pulseMeasure))
            .flatMap { $0 }
            .flatMap(PulseMeasureRule.kind(forWire:))
        // The server keeps the pulse title key on a resting card; the
        // statistic it carries names it.
        if kind == .pulse, pulseMeasure == .restingHeartRate {
            title = String(localized: MetricKind.restingHeartRate.descriptor.title)
        } else {
            title = try Self.resolve(key: titleKey, legacy: c.decodeIfPresent(String.self, forKey: .title))
        }
        unit = try Self.resolve(key: unitKey, legacy: c.decodeIfPresent(String.self, forKey: .unit))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        try c.encode(title, forKey: .title)
        // The keys ride along, so a cached row resolves in the
        // current language when it is read back (see ``titleKey``).
        try c.encodeIfPresent(titleKey, forKey: .titleKey)
        try c.encodeIfPresent(unitKey, forKey: .unitKey)
        // v0.14 / v1.11.5 — straight encode (no sleep ×60 re-encode hack). Since
        // `init(from:)` no longer rewrites sleep (the server sends hours
        // directly), encode is a plain inverse and the SWR cache round-trip
        // (`SWRCoordinator.observe` re-encodes then re-decodes) stays the
        // identity for every kind.
        try c.encodeIfPresent(latestValue, forKey: .latestValue)
        try c.encode(sparkline, forKey: .sparkline)
        try c.encodeIfPresent(secondaryValue, forKey: .secondaryValue)
        try c.encode(unit, forKey: .unit)
        try c.encode(trend, forKey: .trend)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
        try c.encodeIfPresent(trendSentiment, forKey: .trendSentiment)
        try c.encodeIfPresent(direction, forKey: .direction)
        // A delivered null survives the SWR round trip as null, so a cached
        // card keeps hiding its arrow.
        if deliversTrendWindow {
            try c.encode(trendWindowDays, forKey: .trendWindowDays)
        }
        // Kept through the SWR round trip, so a cached resting card stays one.
        try c.encodeIfPresent(pulseMeasure?.availabilitySummaryKey, forKey: .pulseMeasure)
    }

    /// Build 7 / item 7.3 — decode `kind` with the summary route's short-token
    /// aliases bridged onto the domain `MetricKind`.
    ///
    /// The `/api/dashboard/summary` route documents `kind` as "iOS-friendly
    /// (camelCase)" and for all but one kind it equals the `MetricKind` raw value.
    /// The exception is **BMI**: the summary emits the short `"bmi"` token while
    /// the domain raw value is `"bodyMassIndex"` (the camelCase mirror of the
    /// server `MeasurementType` used by the series / snapshot paths). Without this
    /// bridge the strict per-element `MetricKind` decode threw on `"bmi"` and the
    /// tolerant `SkipUnknown` wrapper dropped the whole tile (the reported "BMI
    /// tile never renders"). We accept BOTH tokens so a summary payload AND a SWR
    /// cache round-trip (which re-encodes the raw value `"bodyMassIndex"`) decode.
    /// `mood` needs no alias — its raw value already equals the summary token.
    private static func decodeKind(from c: KeyedDecodingContainer<CodingKeys>) throws -> MetricKind {
        let raw = try c.decode(String.self, forKey: .kind)
        if let kind = MetricKind(rawValue: raw) { return kind }
        switch raw {
        case "bmi": return .bmi
        default:
            // Preserve the original strict-decode error semantics for a genuinely
            // unknown kind so the tolerant `SkipUnknown` wrapper drops just this
            // tile (never the whole array).
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: c,
                debugDescription: "Unknown dashboard metric kind: \(raw)"
            )
        }
    }

    /// Tolerant title/unit resolution shared by both fields.
    ///
    /// 1. `key` present (server v1.5.5 `titleKey`/`unitKey`) → resolve against
    ///    the app's `Localizable.xcstrings`. In the SPM/unit-test context the
    ///    main bundle carries no catalogue, so `String(localized:)` returns the
    ///    key verbatim — that is still a stable, non-crashing value.
    /// 2. else `legacy` (pre-v1.5.5 translated `title`/`unit`) → use as-is.
    /// 3. else empty string (a brand-new metric with neither field).
    static func resolve(key: String?, legacy: String?) -> String {
        if let key, !key.isEmpty {
            let resolved = String(localized: String.LocalizationValue(key))
            // A key this build's catalog lacks resolves to itself; the legacy
            // translated field is the better answer then.
            if resolved != key || legacy?.isEmpty != false { return resolved }
        }
        return legacy ?? ""
    }
}

public enum TrendIndicator: String, Codable, Sendable, TolerantServerEnum {
    case up
    case down
    case flat
    /// Also the landing case for a trend token this build does not know
    /// (#115 · 1.7). The decode used to throw and fail the whole tile.
    case unknown

    public static let unknownFallback = TrendIndicator.unknown
    public static let wireVocabulary: StaticString = "dashboard trend"
}

public extension DashboardMetric {
    /// Convenience: formatierter Anzeigetext für das Dashboard. Nil-Werte
    /// werden als Em-Dash gerendert ("noch keine Daten"). BP hängt Diastolisch
    /// hinten dran, sofern vorhanden.
    var displayValue: String {
        guard let latest = latestValue, latest.isFinite else { return "—" }
        if let secondary = secondaryValue {
            // `latestValue`/`secondaryValue` decode unsanitized
            // from the server (`1e400` → +inf, a server-side divide → NaN, a
            // finite `1e30` out of `Int.range`). `Int()` of any of those TRAPS
            // at runtime → dashboard crash. Route both operands through
            // `Int(safeServer:)`; a non-finite OR out-of-range tile value
            // renders the em-dash placeholder, never crashes.
            guard let sys = Int(safeServer: latest), let dia = Int(safeServer: secondary) else { return "—" }
            return "\(sys)/\(dia)"
        }
        return latest.formatted(.number.precision(.fractionLength(0 ... 1)))
    }

    /// `true` when the server-summary snapshot carries a real BP reading:
    /// both components present, finite, and `> 0`. A malformed `0/77` snapshot
    /// (a seed/validation gap the server is fixing) must NOT paint on the
    /// dashboard tile's cold-launch first frame before the guarded
    /// `MetricDataState` fan-out resolves the true latest. Meaningful only for
    /// the blood-pressure tile; non-BP metrics carry no `secondaryValue`.
    var hasDisplayableBloodPressureSnapshot: Bool {
        guard let sys = latestValue, sys.isFinite, sys > 0,
              let dia = secondaryValue, dia.isFinite, dia > 0 else { return false }
        return true
    }
}
