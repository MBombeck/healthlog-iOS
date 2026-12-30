import Foundation
import SwiftUI

/// UI-facing view model for the Persönliche-Rekorde
/// surface (`PersonalRecordsScreen`).
///
/// **Why this exists separate from `PersonalRecordDTO`:** the wire DTO is
/// the server contract — flat fields, no view-state, no derived metadata.
/// The new Records screen needs richer per-row affordances:
/// - kind-tinted hero gradient (mapped from `metricType`),
/// - mini sparkline of the 30-day trajectory leading to the record (with a
///   peak marker on the day the record was achieved),
/// - delta-chip ("+12% vs. letztem Monat" / "Neuer Rekord!"),
/// - the periods it falls into ("Allzeit" / "Dieses Jahr" / "Dieser Monat" /
///   "Diese Woche") so the segmented picker can filter without re-fetch.
///
/// The view model wraps the DTO (`base`) so server-shipped fields stay the
/// source of truth; everything else is computed at enrichment time
/// (`PersonalRecordsStore.enrich(...)`).
///
/// **Hero selection:** `impressiveness` is a deterministic 0-1 score the
/// hero card uses to pick the "most impressive" record across the user's
/// list. Higher = more impressive. Server may set this directly via
/// `recordImpressiveness` on the wire (future); for derived rows we
/// compute it from `value` × `bucket-recency-weight` so a fresh streak
/// outranks a stale all-time max in the hero slot.
public struct PersonalRecord: Identifiable, Sendable, Equatable {
    public let id: String
    public let base: PersonalRecordDTO
    public let kind: MetricKind?
    /// 30-day trajectory leading to (and including) the record day. Empty
    /// when no series data is available — the card then renders the value
    /// + date only without a sparkline.
    public let sparklineValues: [Double]
    /// 0-based index of the record day inside `sparklineValues`. `nil`
    /// when `sparklineValues` is empty.
    public let peakIndex: Int?
    /// Previous record value (next-best entry of the same metric type)
    /// for the delta chip. `nil` when this is the first record for the
    /// kind — the chip then renders as "Neuer Rekord!".
    public let previousValue: Double?
    /// Every period the record's day falls into, for the filter.
    public let buckets: Set<TimeBucket>
    /// The narrowest of them, for the hero ranking.
    public var bucket: TimeBucket {
        TimeBucket.narrowest(of: buckets)
    }

    /// Deterministic 0-1 score for hero selection (higher = more
    /// impressive). Used by `PersonalRecordsStore.heroRecord`.
    public let impressiveness: Double

    public init(
        id: String,
        base: PersonalRecordDTO,
        kind: MetricKind?,
        sparklineValues: [Double],
        peakIndex: Int?,
        previousValue: Double?,
        buckets: Set<TimeBucket>,
        impressiveness: Double
    ) {
        self.id = id
        self.base = base
        self.kind = kind
        self.sparklineValues = sparklineValues
        self.peakIndex = peakIndex
        self.previousValue = previousValue
        self.buckets = buckets
        self.impressiveness = impressiveness
    }

    /// Delta vs the previous record. `nil` when no previous record exists
    /// — the UI treats `nil` as "Neuer Rekord!".
    public var delta: Delta? {
        guard let previousValue else { return nil }
        let raw = base.value - previousValue
        guard previousValue.isFinite, previousValue != 0 else {
            return Delta(absolute: raw, percent: nil)
        }
        let percent = raw / previousValue
        return Delta(absolute: raw, percent: percent)
    }

    public struct Delta: Sendable, Equatable {
        public let absolute: Double
        /// `nil` when the previous value is zero (percent undefined).
        public let percent: Double?
    }
}

/// Time-bucket the user can filter by on the Records screen.
///
/// **Buckets are anchored to the user's current calendar** — switching
/// time-zones between sessions re-classifies records relative to the
/// fresh "now". This matches the operator's mental model: "Diese Woche"
/// means the calendar-week the user is in right now.
public enum TimeBucket: String, CaseIterable, Identifiable, Sendable {
    // Declaration order drives the segmented-picker order
    // (`allCases`). The operator wants the most-recent window FIRST (left) and
    // selected by default: Diese Woche → Dieser Monat → Dieses Jahr → Allzeit.
    // Raw values are unchanged, so persisted selections are untouched — only
    // the visual order flipped.
    case week
    case month
    case year
    case allTime

    public var id: String {
        rawValue
    }

    /// String-Catalog key for the segmented picker; the picker renders it via
    /// `Text(LocalizedStringKey(...))`. These were the German words
    /// themselves ("Allzeit", "Dieses Jahr", …), which are no catalog keys, so
    /// the English UI showed German segments.
    public var label: String {
        switch self {
        case .allTime: "records.bucket.allTime"
        case .year: "records.bucket.year"
        case .month: "records.bucket.month"
        case .week: "records.bucket.week"
        }
    }

    /// Every period `achievedAt` falls into, seen from `now`.
    ///
    /// Each one is asked on its own. A week does not lie inside a month or a
    /// year: the first of January 2027 is a Friday, and a record from the
    /// Tuesday before is this week's, but neither this month's nor this
    /// year's. The filter used to infer the wider periods from the narrowest
    /// and showed it under both.
    public static func buckets(
        achievedAt: Date,
        now: Date,
        calendar: Calendar = HLWeekStart.bucketCalendar()
    ) -> Set<TimeBucket> {
        let spans: [(TimeBucket, Calendar.Component)] = [(.week, .weekOfYear), (.month, .month), (.year, .year)]
        return Set(spans.filter { calendar.isDate(achievedAt, equalTo: now, toGranularity: $0.1) }.map(\.0))
            .union([.allTime])
    }

    /// The narrowest period of a set, `.allTime` for an empty one.
    static func narrowest(of buckets: Set<TimeBucket>) -> TimeBucket {
        allCases.first(where: buckets.contains) ?? .allTime
    }
}

/// Resolves the canonical iOS `MetricKind` for a server `metricType`
/// enum value. Returns `nil` for unknown types so the screen can render
/// the row generically without a kind-specific tint / sparkline / icon.
///
/// **Pattern:** mirrors `MetricTypeLocalisation.dictionary` but emits a
/// `MetricKind` instead of a German label. Single source of truth for
/// metric-type → kind resolution; no per-call-site switch ladders.
public enum MetricTypeKindResolver {
    public static func kind(forMetricType raw: String) -> MetricKind? {
        let key = raw.uppercased()
        return dictionary[key]
    }

    private static let dictionary: [String: MetricKind] = [
        "WEIGHT": .weight,
        "BMI": .bmi,
        "BODY_FAT": .bodyFat,
        "BLOOD_PRESSURE": .bloodPressure,
        "BLOOD_PRESSURE_SYS": .bloodPressure,
        "BLOOD_PRESSURE_DIA": .bloodPressure,
        "BP_SYSTOLIC": .bloodPressure,
        "BP_DIASTOLIC": .bloodPressure,
        "PULSE": .pulse,
        "RESTING_HR": .restingHeartRate,
        "RESTING_HEART_RATE": .restingHeartRate,
        "HRV": .hrv,
        "HEART_RATE_VARIABILITY": .hrv,
        "VO2_MAX": .vo2Max,
        "OXYGEN_SATURATION": .spo2,
        "BODY_TEMPERATURE": .bodyTemperature,
        "ACTIVITY_STEPS": .steps,
        "SLEEP_DURATION": .sleep,
        "SLEEP_ASLEEP": .sleep,
        "SLEEP_IN_BED": .sleep,
        "BLOOD_GLUCOSE": .glucose,
        "BLOOD_GLUCOSE_FASTING": .glucose,
        "BLOOD_GLUCOSE_POSTPRANDIAL": .glucose,
        "BLOOD_GLUCOSE_RANDOM": .glucose,
        "BLOOD_GLUCOSE_BEDTIME": .glucose,
        // The activity totals the server keeps records for: without a kind
        // their cards fell back to the rosette while every other card showed
        // its metric's symbol.
        "FLIGHTS_CLIMBED": .flightsClimbed,
        "TIME_IN_DAYLIGHT": .timeInDaylight,
        "ACTIVE_ENERGY_BURNED": .activeEnergy,
        "WALKING_RUNNING_DISTANCE": .distanceWalkingRunning
    ]
}

/// Kind-specific tint used by the `RecordCard` glyph.
///
/// **v0.6.1 mono refresh:** the per-kind Dracula-palette hue mapping is
/// collapsed to a single `HLText.primary` so the record cards live in
/// the same monochrome key as the rest of the app. Differentiation
/// comes from the SF Symbol + headline copy per kind, not from a
/// per-metric hue.
public enum PersonalRecordKindTint {
    public static func color(for _: MetricKind?) -> Color {
        HLText.primary
    }
}
