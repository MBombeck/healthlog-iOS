// The list/series read-path wire shapes move out of
// `Measurement.swift`. **Pure move** (same module, same access levels, same
// behaviour); only the file boundary changes. `MetricKind` gained two cases so
// no server measurement type is dropped any more, and `Measurement.swift` sits
// against a baselined length ceiling — these five response shapes are the piece
// with the cleanest boundary, so they pay for the lines.
import Foundation

/// List-Endpoint-Wrapper. Server liefert `{ measurements: [...], meta: {...} }`.
public struct MeasurementListResponse: Codable, Sendable {
    public let measurements: [Measurement]
    public let meta: ListMeta?

    public struct ListMeta: Codable, Sendable {
        public let total: Int?
        public let limit: Int?
        public let offset: Int?
    }
}

/// Series-Endpoint Antwort.
///
/// **Server unit-at-source.** Since server v1.16.16 the
/// `GET /api/measurements/series` payload carries an explicit `unit` token
/// (e.g. glucose `"mg/dL"` | `"mmol/L"`, per the user's preference) and the
/// `points[].value` + `stats` are ALREADY CONVERTED to that unit server-side —
/// iOS must NOT re-convert (no client `convertGlucose` runs on series points;
/// re-converting would be the 18× double-convert hazard). Read `unit` from the
/// payload and use it as the display label; never assume mg/dL. The field is
/// decoded leniently (`decodeIfPresent`) so an older server that omits it keeps
/// today's behaviour (the per-`MetricKind` hardcoded unit). Resolve the display
/// label through ``resolvedUnit(for:)`` so the consumer never hardcodes.
public struct MeasurementSeries: Codable, Sendable {
    public let kind: MetricKind
    public let points: [SeriesPoint]
    public let stats: SeriesStats
    /// The server-resolved display unit for this series (v1.16.16
    /// unit-at-source). `nil` on an older server / a kind the server doesn't
    /// unit-stamp → the consumer falls back to the per-`MetricKind` default.
    public let unit: String?
    /// #135 (server v1.43) — which way a change of this metric counts for this
    /// person. `nil` on an older server: the change stays uncoloured.
    public let direction: TrendVerdict?
    /// First and last day value of the window and how that change
    /// counts. `nil` under two days and on an older server.
    public let change: SeriesChange?
    /// The lines the server asks the chart to draw, in this series'
    /// unit. `nil` on a server before v1.43, `[]` when there is nothing to draw.
    public let referenceLines: [SeriesReferenceLine]?
    /// The steps of each day as the server counts them (server 1.51.0,
    /// `measurements.series-day-totals`), oldest first; `nil` for every other
    /// kind and on an older server. Where they are there, ``points`` holds one
    /// point per day built from them, so nothing downstream adds up single
    /// readings of several sources again.
    public let dayTotals: [SeriesDayTotal]?
    /// M8 — the per-day statistics of the full series, kept when the points
    /// are thinned out for drawing (``SeriesDayStats``). Never on the wire.
    public let dayStats: SeriesDayStats?

    public init(
        kind: MetricKind,
        points: [SeriesPoint],
        stats: SeriesStats,
        unit: String? = nil,
        direction: TrendVerdict? = nil,
        change: SeriesChange? = nil,
        referenceLines: [SeriesReferenceLine]? = nil,
        dayTotals: [SeriesDayTotal]? = nil,
        dayStats: SeriesDayStats? = nil
    ) {
        self.kind = kind
        self.points = points
        self.stats = stats
        self.unit = unit
        self.direction = direction
        self.change = change
        self.referenceLines = referenceLines
        self.dayTotals = dayTotals
        self.dayStats = dayStats
    }

    /// The same series with other points and stats (downsampled, patched,
    /// converted): the server's unit, verdict and reference lines ride along.
    public func replacing(
        points: [SeriesPoint],
        stats: SeriesStats? = nil,
        dayStats: SeriesDayStats? = nil
    ) -> MeasurementSeries {
        MeasurementSeries(
            kind: kind,
            points: points,
            stats: stats ?? self.stats,
            unit: unit,
            direction: direction,
            change: change,
            referenceLines: referenceLines,
            dayTotals: dayTotals,
            dayStats: dayStats ?? self.dayStats
        )
    }

    private enum CodingKeys: String, CodingKey {
        case kind, points, stats, unit, direction, change, referenceLines, dayTotals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Tolerant like every server-owned token: a `kind` this build
        // cannot name lands on the `.unknown` sentinel and the points survive,
        // instead of failing the whole chart. A non-string is still drift.
        let rawKind = try c.decode(String.self, forKey: .kind)
        if let known = MetricKind(rawValue: rawKind) {
            kind = known
        } else {
            UnknownServerEnumLog.noteFirstSighting(
                of: rawKind, vocabulary: "series kind", consequence: "decoded as the unknown sentinel, points kept"
            )
            kind = .unknown
        }
        let rows = try c.decode([SeriesPoint].self, forKey: .points)
        let rowStats = try c.decode(SeriesStats.self, forKey: .stats)
        dayTotals = kind == .steps ? try? c.decodeIfPresent([SeriesDayTotal].self, forKey: .dayTotals) : nil
        // `stats` counts single rows, so it goes with the points.
        points = dayTotals.map(SeriesDayTotal.points) ?? rows
        stats = dayTotals == nil ? rowStats : SeriesDayTotal.stats(points)
        // Tolerant: absent OR JSON `null` both decode to `nil` (older server).
        unit = try c.decodeIfPresent(String.self, forKey: .unit)
        // Additive v1.43 fields, each tolerant on its own: a block this
        // build cannot read degrades to "not sent", never a failed chart.
        direction = try? c.decodeIfPresent(TrendVerdict.self, forKey: .direction)
        change = try? c.decodeIfPresent(SeriesChange.self, forKey: .change)
        referenceLines = SeriesReferenceLine.decodeList(from: c, forKey: .referenceLines)
        dayStats = nil
    }

    /// The display unit label for this series — the server-resolved `unit`
    /// (v1.16.16 unit-at-source) when present, else the per-`MetricKind`
    /// hardcoded default. The server value is authoritative and is
    /// rendered as-is; iOS never re-converts the pre-converted `points`/`stats`.
    public func resolvedUnit(for kind: MetricKind) -> String {
        if let unit, !unit.isEmpty { return unit }
        return kind.unit
    }
}

public struct SeriesPoint: Codable, Sendable, Identifiable {
    public let id: String
    public let at: Date
    public let value: Double
    public let secondary: Double? // diastolic for BP
    /// The calendar day a day's value stands for (`YYYY-MM-DD`), `nil` for a
    /// reading. Set by ``MeasurementSeries/onDeviceDays(accountZone:device:)``.
    public internal(set) var dayKey: String?

    /// The same point with another value.
    func with(value: Double, secondary: Double?) -> SeriesPoint {
        SeriesPoint(id: id, at: at, value: value, secondary: secondary, dayKey: dayKey)
    }
}

/// One day of `dayTotals` on the step series: the person's own calendar day,
/// one source per day. A day without a reading is missing, never 0.
public struct SeriesDayTotal: Codable, Sendable, Equatable {
    /// `YYYY-MM-DD`.
    public let day: String
    public let value: Double
    /// The source the day is counted from, as sent (`GARMIN`).
    public let source: String

    public init(day: String, value: Double, source: String) {
        self.day = day
        self.value = value
        self.source = source
    }

    var rowID: String {
        "day:\(day)"
    }

    /// One point per day at its noon, which falls on that day in every zone
    /// the app reads it in; today no later than now. The last day can be the
    /// profile's tomorrow, for somebody who travelled east: it stays. The id is no row to edit
    /// (``Measurement/isSyntheticServerRowID(_:)``).
    static func points(_ totals: [SeriesDayTotal]) -> [SeriesPoint] {
        let now = Date.now
        return totals.compactMap { total in
            CalendarDate.localDay(total.day).map {
                SeriesPoint(
                    id: total.rowID,
                    at: Calendar.current.isDateInToday($0) ? min($0, now) : $0,
                    value: total.value,
                    secondary: nil
                )
            }
        }
    }

    static func stats(_ points: [SeriesPoint]) -> SeriesStats {
        let values = points.map(\.value)
        guard let low = values.min(), let high = values.max() else {
            return SeriesStats(mean: 0, min: 0, max: 0, stdDev: 0, count: 0)
        }
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        return SeriesStats(mean: mean, min: low, max: high, stdDev: variance.squareRoot(), count: values.count)
    }
}

public extension MeasurementSeries {
    /// Whether the phone's own step count may stand in for today: where the
    /// server counts today from another source, the phone would show one number
    /// today and another one tomorrow.
    func phoneCountsToday(on day: Date = .now, calendar: Calendar = .current) -> Bool {
        let key = CalendarDate.key(forPicked: day, calendar: calendar)
        guard let today = dayTotals?.last(where: { $0.day == key }) else { return true }
        return today.source == "APPLE_HEALTH"
    }
}

public struct SeriesStats: Codable, Sendable {
    public let mean: Double
    public let min: Double
    public let max: Double
    public let stdDev: Double
    public let count: Int
}

/// Effective range für Threshold-Checks. Spiegelt Server-Logik aus `src/lib/analytics/effective-range.ts`.
public struct EffectiveRange: Codable, Sendable {
    public let kind: MetricKind
    public let warnLow: Double?
    public let warnHigh: Double?
    public let criticalLow: Double?
    public let criticalHigh: Double?
}

extension MeasurementSeries: EmptyCacheAnswer {
    /// No points in the window: the kind has no readings there.
    public var isEmptyAnswer: Bool {
        points.isEmpty
    }
}
