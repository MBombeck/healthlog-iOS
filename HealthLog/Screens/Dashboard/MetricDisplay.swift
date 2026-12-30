import Foundation

/// Single source of truth for "what does this metric look like right now"
/// across the dashboard cards (`HLDashboardTile` / `MetricsGrid`).
///
/// Computed from the (summary-endpoint `DashboardMetric`) + (unified
/// `MetricDataState` from `DashboardStore.metricStates[kind]`). The state
/// shadows the summary endpoint once it resolves, so every surface gets
/// the SAME empty-vs-ready predicate the chart detail consumes. This is
/// the PB5-review F2 fix: every card now reads the same projection.
///
/// **Rendering contract:**
/// - `.unknown` / `.loading` → fall through to the summary snapshot
///   (`metric.formattedPrimary()`) so cold-launch first-paint still
///   shows a value when the summary said something.
/// - `.empty(.outsideRange(latestAt:))` → "—" with a "Letzte Messung vor
///   X Tagen" secondary line.
/// - `.empty(.sourceFiltered)` → "—" with "Keine Messungen für die
///   gewählte Quelle".
/// - `.empty(.noData)` → "—" with "Noch keine Daten".
/// - `.ready(latest:_)` → format the latest measurement; BP composite
///   short-circuits to "—" when the diastolic peer is missing.
public struct MetricDisplay: Equatable, Sendable {
    public let valueText: String
    public let secondaryLine: String?
    /// The day a day total belongs to, named when it is not today
    /// ("Yesterday"). A total without its day reads as today's, so every
    /// surface that prints ``valueText`` of a cumulative kind prints this
    /// with it, also one that leaves out ``secondaryLine``.
    public let totalDay: String?
    public let isEmptyForDisplay: Bool
    /// Unit-aware suffix for this metric. For the re-unitable
    /// families (weight / blood-pressure / glucose) this reflects the user's
    /// chosen unit; otherwise the descriptor's canonical `unitLabel`.
    public let unitSuffix: String

    /// Compose a display projection from the dashboard summary metric +
    /// the unified data-state. Calendar-day math is clamped at 0 so a
    /// clock-skewed future timestamp doesn't render "vor -2 Tagen"
    /// (defensive against HK background-delivery race / manual entry).
    ///
    /// `now` + `calendar` are injectable so tests can fixture a stable
    /// "today" without freezing the real clock. Production call-sites omit
    /// them and pick up `Date.now` + `Calendar.current` — the same values
    /// `cumulativeTodaySum` used pre-HP3, so behaviour is unchanged for
    /// runtime callers.
    public init(
        metric: DashboardMetric,
        dataState: MetricDataState,
        now: Date = .now,
        calendar: Calendar = .current,
        liveTodayStepsOverride: Double? = nil,
        units: UnitPreferences = .standard
    ) {
        let descriptor = metric.kind.descriptor
        unitSuffix = metric.unitSuffix(units: units)

        if metric.kind.isCumulative, let total = Self.dayTotal(
            metric: metric,
            dataState: dataState,
            liveToday: metric.kind == .steps ? liveTodayStepsOverride : nil,
            now: now,
            calendar: calendar
        ) {
            // A sum-per-day kind reads as the total of one day, never as its
            // latest single sample. The line under it says which day when it
            // is not today; the seven-day rule below is for single readings.
            valueText = MetricDisplay.formatScalar(total.value, kind: metric.kind, style: descriptor.formatStyle, units: units)
            totalDay = total.day.flatMap { Self.dayName($0, now: now, calendar: calendar) }
            secondaryLine = totalDay
            isEmptyForDisplay = false
            return
        }
        totalDay = nil

        switch dataState {
        case let .ready(latest, _):
            // Composite metrics need both components — half-loaded BP would
            // render "124" with no diastolic, contradicting the accessibility
            // label ("noch keine Daten") for the same surface.
            if descriptor.formatStyle == .bloodPressureCompound, metric.secondaryValue == nil {
                valueText = "—"
                secondaryLine = String(localized: "No data yet")
                isEmptyForDisplay = true
                return
            }
            // BP composite happy-path uses the paired value carried inside
            // `MeasurementValue.bloodPressure`; scalar metrics format the
            // primary directly.
            if descriptor.formatStyle == .bloodPressureCompound {
                if case let .bloodPressure(s, d) = latest.value {
                    valueText = MetricDisplay.formatBloodPressure(systolic: s, diastolic: d, units: units)
                } else {
                    valueText = "—"
                }
            } else {
                valueText = MetricDisplay.formatScalar(latest.primaryValue, kind: metric.kind, style: descriptor.formatStyle, units: units)
            }
            // Fresh-but-old data carries a visible
            // recency hint ("Last measurement X days ago") once the newest
            // sample is ≥ 7 days old. Pre-fix a `.ready` tile with a
            // 3-week-old weight showed the value with zero context.
            secondaryLine = Self.recencyLine(latestAt: latest.recordedAt, now: now, calendar: calendar)
            isEmptyForDisplay = false

        case let .empty(reason):
            valueText = "—"
            isEmptyForDisplay = true
            switch reason {
            case .noData:
                secondaryLine = String(localized: "No data yet")
            case let .outsideRange(latestAt):
                let raw = calendar.dateComponents([.day], from: latestAt, to: now).day ?? 0
                let days = max(0, raw)
                secondaryLine = String(localized: "Last measurement \(days) days ago")
            case .sourceFiltered:
                secondaryLine = String(localized: "No measurements for the selected source")
            }

        case .unknown, .loading:
            // No state resolved yet — defer to the summary snapshot for
            // first paint. Composite-incomplete short-circuits to empty
            // for the same reason as the ready branch above.
            // A BP snapshot must carry BOTH components AND both > 0 to
            // paint on the cold-launch first frame; otherwise a malformed
            // `0/77` server snapshot would flash before the guarded
            // MetricDataState fan-out resolves the real latest.
            if descriptor.formatStyle == .bloodPressureCompound,
               !metric.hasDisplayableBloodPressureSnapshot
            {
                valueText = "—"
                secondaryLine = String(localized: "No data yet")
                isEmptyForDisplay = true
                return
            }
            valueText = metric.formattedPrimary(units: units)
            secondaryLine = nil
            isEmptyForDisplay = metric.latestValue == nil
        }
    }

    /// Mirrors `MetricKindDescriptor.formattedPrimary` for the scalar
    /// formatters. Kept local so callers that hold a `Measurement`
    /// directly (not a `DashboardMetric`) can route through the same
    /// formatter path.
    private static func formatScalar(
        _ latest: Double,
        kind: MetricKind,
        style: MetricKindDescriptor.FormatStyle,
        units: UnitPreferences
    ) -> String {
        // `latest` is an unsanitized server / HK-direct scalar;
        // every `Int(...)` below traps on non-finite AND out-of-`Int.range`.
        // Reject non-finite at the gate; route each integer conversion through
        // `Int(safeServer:)` → em-dash on an unrepresentable value.
        guard latest.isFinite else { return "—" }
        // Re-unitable families convert into the account's
        // unit through the one central formatter; the identity branch (and
        // every other kind) keeps the descriptor style. BP is never a scalar
        // here (the caller checks `formatStyle` first).
        return MetricValueFormatter.account(latest, kind: kind, units: units) { converted in
            MetricValueFormatter.styled(converted, style: style)
        }
    }

    /// Formats a `sys/dia` pair in the chosen BP unit. mmHg stays
    /// integer-grained; kPa renders 1 decimal.
    private static func formatBloodPressure(
        systolic s: Double,
        diastolic d: Double,
        units: UnitPreferences
    ) -> String {
        let sysValue = units.convertBloodPressure(s)
        let diaValue = units.convertBloodPressure(d)
        if units.bloodPressure == .mmHg {
            // Em-dash if either BP operand is non-finite / OOR.
            return Double.safeServerBPString(systolic: sysValue, diastolic: diaValue)
        }
        return "\(HLValueFormat.number(sysValue, fractionDigits: 1 ... 1))/\(HLValueFormat.number(diaValue, fractionDigits: 1 ... 1))"
    }

    /// Staleness threshold (in calendar days) above
    /// which a `.ready` value carries the visible "Last measurement X days
    /// ago" recency hint. Below it the tile stays clean (a value from this
    /// week needs no caveat).
    nonisolated static let recencyHintThresholdDays = 7

    /// Recency hint for fresh-but-old `.ready`
    /// values. Returns `nil` when the sample is younger than
    /// ``recencyHintThresholdDays``. Day-math is clamped at 0 (clock-skewed
    /// future timestamps must never render "vor -2 Tagen" — same F7 guard as
    /// the `.outsideRange` line). Pure + nonisolated for Swift Testing.
    nonisolated static func recencyLine(
        latestAt: Date,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> String? {
        let raw = calendar.dateComponents([.day], from: latestAt, to: now).day ?? 0
        let days = max(0, raw)
        guard days >= recencyHintThresholdDays else { return nil }
        return String(localized: "Last measurement \(days) days ago")
    }

    /// A total and the day it was counted on; `day` is `nil` when the source
    /// names none (a summary card without a date).
    struct DayTotal: Equatable {
        let value: Double
        let day: Date?
    }

    /// The one rule for the figure of a sum-per-day kind: today's live read
    /// from Apple Health (the server keeps the first batch of a day), unless the
    /// server counts today from another source (``liveTodaySteps(_:samples:now:calendar:)``), else
    /// today's rows, else the last day that has any, else before the state
    /// resolved the summary's figure. `nil` when there is none.
    ///
    /// An empty today is not zero: HealthKit answers a missing read
    /// permission the same way, so the last known day stands, with its name.
    nonisolated static func dayTotal(
        metric: DashboardMetric,
        dataState: MetricDataState,
        liveToday: Double?,
        now: Date,
        calendar: Calendar
    ) -> DayTotal? {
        switch dataState {
        case .empty:
            return nil
        case let .ready(latest, samples):
            if let live = liveTodaySteps(liveToday, samples: samples, now: now, calendar: calendar) {
                return DayTotal(value: live, day: now)
            }
            for day in [now, latest.recordedAt] {
                if let sum = total(of: samples, on: day, calendar: calendar) { return DayTotal(value: sum, day: day) }
            }
            return DayTotal(value: latest.primaryValue, day: latest.recordedAt)
        case .unknown, .loading:
            if let liveToday { return DayTotal(value: liveToday, day: now) }
            return metric.latestValue.map { DayTotal(value: $0, day: metric.updatedAt) }
        }
    }

    /// The phone's own count for today, unless the server's total of today
    /// (``SeriesDayTotal``, server 1.51.0) is counted from another source: that
    /// one stands tomorrow as well.
    nonisolated static func liveTodaySteps(
        _ live: Double?,
        samples: [Measurement],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Double? {
        let today = "day:\(CalendarDate.key(forPicked: now, calendar: calendar))"
        let countedElsewhere = samples.contains { $0.id == today && $0.source != .appleHealth }
        return countedElsewhere ? nil : live
    }

    /// "Yesterday", or the date of an earlier day; `nil` for today. Whole
    /// calendar days, so 06:30 is a new day even six hours after the last row.
    nonisolated static func dayName(_ day: Date, now: Date, calendar: Calendar) -> String? {
        guard !calendar.isDate(day, inSameDayAs: now) else { return nil }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           calendar.isDate(day, inSameDayAs: yesterday)
        {
            return String(localized: "Yesterday")
        }
        return HLDateFormat.dayMonth(day)
    }

    /// Today's total (``total(of:on:calendar:)``); `nil` when no row is from
    /// today.
    nonisolated static func cumulativeTodaySum(
        samples: [Measurement],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Double? {
        total(of: samples, on: now, calendar: calendar)
    }

    /// The total of the calendar day `day` falls on. Pure and nonisolated.
    ///
    /// **One source, never the sum of several** (bughunt #4). The wide page
    /// carries raw rows without the source ladder: Apple Health and a
    /// Garmin, Oura, Polar or Withings account each write the same day's
    /// total, and adding them doubled the tile. The samples are summed per
    /// source and the largest single-source total stands (ties by the
    /// source name, so the pick is stable).
    nonisolated static func total(of samples: [Measurement], on day: Date, calendar: Calendar) -> Double? {
        let rows = samples.filter { calendar.isDate($0.recordedAt, inSameDayAs: day) }
        guard !rows.isEmpty else { return nil }
        let bySource = Dictionary(grouping: rows, by: \.source.rawValue)
            .mapValues { rows in rows.reduce(0.0) { $0 + $1.primaryValue } }
        return bySource.max { lhs, rhs in
            lhs.value == rhs.value ? lhs.key > rhs.key : lhs.value < rhs.value
        }?.value
    }
}
