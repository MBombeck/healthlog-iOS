import Foundation

// Extracted from `MeasurementListScreen.swift` so the screen
// stays under the 600-line SwiftLint `file_length` baseline once the
// v0.5.5.1 chip + search filter additions landed. Types + algorithms
// are unchanged (same module, same module-internal access); only the
// file boundary moves. `MeasurementBucketingTests` continues to import
// `@testable import HealthLog` and lock the contract.

/// Apple-Health-style section bucketing for the Verlauf list. Pure value-
/// type transform over `[Measurement]` — testable without spinning up the
/// screen.
enum MeasurementSection: Identifiable, Equatable {
    case day(date: Date, items: [Measurement])
    case weeklySummary(weekStart: Date, items: [Measurement])
    case monthlySummary(monthStart: Date, items: [Measurement])

    var id: String {
        switch self {
        case let .day(date, _):
            "day-\(date.timeIntervalSince1970)"
        case let .weeklySummary(start, _):
            "week-\(start.timeIntervalSince1970)"
        case let .monthlySummary(start, _):
            "month-\(start.timeIntervalSince1970)"
        }
    }
}

enum MeasurementBucketing {
    /// Boundary for collapsing a week into a summary row. >threshold triggers
    /// aggregation; ≤threshold renders per-day rows. Mirrors Apple Health's
    /// rollup-when-noisy behaviour.
    static let weeklyThreshold: Int = 5

    /// Boundary for collapsing a month into a summary row (only applies past
    /// the 90-day mark).
    static let monthlyThreshold: Int = 20

    /// Rule:
    /// - last 7 days (inclusive of today) → per-day raw rows
    /// - days 8 to 90 → weeklySummary if `>weeklyThreshold` items in that
    ///   ISO week, otherwise per-day raw rows
    /// - older than 90 days → monthlySummary if `>monthlyThreshold` items
    ///   in that month, otherwise per-day raw rows
    static func sections(
        for items: [Measurement],
        now: Date = .now,
        calendar: Calendar = HLWeekStart.bucketCalendar()
    ) -> [MeasurementSection] {
        let sorted = items.sorted { $0.recordedAt > $1.recordedAt }
        guard !sorted.isEmpty else { return [] }

        var recent: [Measurement] = []
        var midRange: [Measurement] = []
        var older: [Measurement] = []
        let recentCutoff = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)) ?? now
        let olderCutoff = calendar.date(byAdding: .day, value: -90, to: calendar.startOfDay(for: now)) ?? now
        for m in sorted {
            if m.recordedAt >= recentCutoff {
                recent.append(m)
            } else if m.recordedAt >= olderCutoff {
                midRange.append(m)
            } else {
                older.append(m)
            }
        }

        var result: [MeasurementSection] = []
        result.append(contentsOf: daySections(for: recent, calendar: calendar))
        result.append(contentsOf: weekRangeSections(for: midRange, calendar: calendar))
        result.append(contentsOf: monthRangeSections(for: older, calendar: calendar))
        return result
    }

    /// Per-day sections — one section per calendar day. Used for the
    /// most-recent 7-day window where users want raw resolution.
    static func daySections(for items: [Measurement], calendar: Calendar) -> [MeasurementSection] {
        let grouped = groupedSorted(items, by: { calendar.startOfDay(for: $0.recordedAt) })
        return grouped.map { day, items in
            .day(date: day, items: items)
        }
    }

    /// Per-week range — emits `weeklySummary` if count > `weeklyThreshold`,
    /// else per-day rows inside that week.
    static func weekRangeSections(for items: [Measurement], calendar: Calendar) -> [MeasurementSection] {
        let grouped = groupedSorted(items, by: { calendar.dateInterval(of: .weekOfYear, for: $0.recordedAt)?.start ?? $0.recordedAt })
        var result: [MeasurementSection] = []
        for (weekStart, weekItems) in grouped {
            if weekItems.count > weeklyThreshold {
                result.append(.weeklySummary(weekStart: weekStart, items: weekItems))
            } else {
                result.append(contentsOf: daySections(for: weekItems, calendar: calendar))
            }
        }
        return result
    }

    /// Per-month range — emits `monthlySummary` if count > `monthlyThreshold`,
    /// else falls back to weekly summaries (or day-rows) inside that month.
    static func monthRangeSections(for items: [Measurement], calendar: Calendar) -> [MeasurementSection] {
        let grouped = groupedSorted(items, by: { calendar.dateInterval(of: .month, for: $0.recordedAt)?.start ?? $0.recordedAt })
        var result: [MeasurementSection] = []
        for (monthStart, monthItems) in grouped {
            if monthItems.count > monthlyThreshold {
                result.append(.monthlySummary(monthStart: monthStart, items: monthItems))
            } else {
                result.append(contentsOf: weekRangeSections(for: monthItems, calendar: calendar))
            }
        }
        return result
    }

    /// Group + sort descending by bucket key, preserving the input's already-
    /// descending recordedAt order inside each bucket.
    private static func groupedSorted<Key: Hashable & Comparable>(
        _ items: [Measurement],
        by key: (Measurement) -> Key
    ) -> [(Key, [Measurement])] {
        var bucketOrder: [Key] = []
        var bucketed: [Key: [Measurement]] = [:]
        for m in items {
            let k = key(m)
            if bucketed[k] == nil {
                bucketed[k] = []
                bucketOrder.append(k)
            }
            bucketed[k]?.append(m)
        }
        // bucketOrder follows input order — items are pre-sorted descending,
        // so the bucket order is implicitly newest-first. Sort explicitly to
        // make the rule independent of input order.
        bucketOrder.sort(by: >)
        return bucketOrder.compactMap { k in
            guard let v = bucketed[k] else { return nil }
            return (k, v)
        }
    }

    // MARK: - Labels

    static func dayLabel(date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) { return String(localized: "Today") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday") }
        if let days = calendar.dateComponents([.day], from: date, to: now).day, days < 7 {
            return HLDateFormat.weekday(date, calendar: calendar)
        }
        // Older buckets add the year when it isn't the current one so a
        // day header from a prior year ("Mo, 14. Juni") is never ambiguous.
        return HLDateFormat.appendingYearIfNeeded(
            date,
            base: .dateTime.weekday(.abbreviated).day().month(),
            relativeTo: now,
            calendar: calendar
        )
    }

    /// Header shown above a weeklySummary section: the calendar week, "KW 41"
    /// or "Week 41". It used to add "(5 bis 11 Okt)": a hand-built
    /// German range (no day points, and "KW" in English too) that repeated
    /// the dates the card below already names.
    static func weekHeader(start: Date, calendar: Calendar = HLWeekStart.bucketCalendar()) -> String {
        let weekOfYear = calendar.component(.weekOfYear, from: start)
        return String(localized: "measurements.weekHeader \(weekOfYear)")
    }

    /// Label inside the summary card — humane "Diese Woche" / explicit week.
    static func weekLabel(start: Date, now: Date = .now, calendar: Calendar = HLWeekStart.bucketCalendar()) -> String {
        if let interval = calendar.dateInterval(of: .weekOfYear, for: now), interval.start == start {
            return String(localized: "This week")
        }
        if let lastWeek = calendar.date(byAdding: .weekOfYear, value: -1, to: now),
           let interval = calendar.dateInterval(of: .weekOfYear, for: lastWeek), interval.start == start
        {
            return String(localized: "Last week")
        }
        let endDate = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        return rangeLabel(start: start, end: endDate)
    }

    static func monthHeader(start: Date, calendar _: Calendar = .current) -> String {
        HLDateFormat.monthYear(start)
    }

    static func monthLabel(start: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if let interval = calendar.dateInterval(of: .month, for: now), interval.start == start {
            return String(localized: "This month")
        }
        if let lastMonth = calendar.date(byAdding: .month, value: -1, to: now),
           let interval = calendar.dateInterval(of: .month, for: lastMonth), interval.start == start
        {
            return String(localized: "Last month")
        }
        return HLDateFormat.monthYear(start, calendar: calendar)
    }

    /// "5. Okt. bis 11. Okt." / "Oct 5 to Oct 11": both ends in the locale's
    /// own day-and-month form (the hand-built "5 bis 11 Okt" dropped the
    /// German day points).
    static func rangeLabel(start: Date, end: Date) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return HLNumberFormat.range(start.formatted(style), end.formatted(style))
    }
}

/// Pure aggregate stats over a Measurement bucket. `secondary*` are populated
/// only when the bucket contains BP readings (diastolic). Moved
/// here alongside `MeasurementBucketing` to keep the pure-data layer in one
/// place.
struct SummaryStats: Equatable {
    let count: Int
    /// `nil` for a bucket of ``MetricKind/unknown`` rows, and only
    /// for those. Every other bucket is one kind in one unit, so a mean is a
    /// statement about comparable readings; `.unknown` is a BUCKET, not a kind,
    /// and two rows in it may carry two different server types this build
    /// cannot name. Averaging them, or drawing a Min/Max band across them, is a
    /// number about nothing. The count survives, because how many readings the
    /// server holds is exactly what the row can honestly say.
    let mean: Double?
    let min: Double?
    let max: Double?
    let secondaryMean: Double?
    let secondaryMin: Double?
    let secondaryMax: Double?

    static func compute(items: [Measurement]) -> SummaryStats {
        // The list is kind-scoped, so the bucket's kind is any item's kind.
        guard items.first?.kind.isUnknown != true else {
            return SummaryStats(
                count: items.count,
                mean: nil,
                min: nil,
                max: nil,
                secondaryMean: nil,
                secondaryMin: nil,
                secondaryMax: nil
            )
        }
        let primaries = items.map(\.primaryValue)
        let secondaries: [Double] = items.compactMap { m in
            if case let .bloodPressure(_, d) = m.value { return d }
            return nil
        }
        let primaryMean = primaries.isEmpty ? 0 : primaries.reduce(0, +) / Double(primaries.count)
        let secondaryMean: Double? = secondaries.isEmpty ? nil : secondaries.reduce(0, +) / Double(secondaries.count)
        return SummaryStats(
            count: items.count,
            mean: primaryMean,
            min: primaries.min() ?? 0,
            max: primaries.max() ?? 0,
            secondaryMean: secondaryMean,
            secondaryMin: secondaries.min(),
            secondaryMax: secondaries.max()
        )
    }
}

// MARK: - Cards of the history list

/// One card of the history list. The readings of a week share a card under
/// the week's name ("Diese Woche", "Letzte Woche", "2. bis 8. Nov."); week
/// summaries of a month share one under the month, month summaries under the
/// year. A day never gets a card of its own: the day stands in each row's
/// title instead.
struct MeasurementListGroup: Identifiable, Equatable {
    enum Header: Equatable {
        case week(start: Date)
        case month(start: Date)
        case year(start: Date)
    }

    let header: Header
    let sections: [MeasurementSection]

    var id: String {
        sections.first.map { "group-\($0.id)" } ?? "group-empty"
    }
}

extension MeasurementBucketing {
    /// The cards for `sections` (newest first, as ``sections(for:now:calendar:)``
    /// returns them): neighbours with the same header merge into one card.
    static func groups(_ sections: [MeasurementSection], calendar: Calendar = HLWeekStart.bucketCalendar()) -> [MeasurementListGroup] {
        var result: [MeasurementListGroup] = []
        for section in sections {
            let header = header(for: section, calendar: calendar)
            if let last = result.last, last.header == header {
                result[result.count - 1] = MeasurementListGroup(header: header, sections: last.sections + [section])
            } else {
                result.append(MeasurementListGroup(header: header, sections: [section]))
            }
        }
        return result
    }

    /// Readings group by their week, week summaries by their month, month
    /// summaries by their year.
    static func header(for section: MeasurementSection, calendar: Calendar) -> MeasurementListGroup.Header {
        switch section {
        case let .day(date, _):
            .week(start: calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date)
        case let .weeklySummary(weekStart, _):
            .month(start: calendar.dateInterval(of: .month, for: weekStart)?.start ?? weekStart)
        case let .monthlySummary(monthStart, _):
            .year(start: calendar.dateInterval(of: .year, for: monthStart)?.start ?? monthStart)
        }
    }

    /// The words over a card.
    static func title(
        of header: MeasurementListGroup.Header,
        now: Date = .now,
        calendar: Calendar = HLWeekStart.bucketCalendar()
    ) -> String {
        switch header {
        case let .week(start): weekLabel(start: start, now: now, calendar: calendar)
        case let .month(start): monthHeader(start: start, calendar: calendar)
        case let .year(start): start.formatted(Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).year())
        }
    }

    /// The title of a reading's row in a week card: the day and the time,
    /// "Heute, 07:30", "Donnerstag, 07:30", "Mo., 2. Nov., 07:30".
    static func rowTitle(_ date: Date, now: Date = .now, calendar: Calendar = HLWeekStart.bucketCalendar()) -> String {
        HLRowDetail.joined([dayLabel(date: date, now: now, calendar: calendar), HLTimeFormat.time(date)]) ?? ""
    }

    /// ``rowTitle(_:now:calendar:)`` for the list beside its detail, 300 pt
    /// wide: the day in its short form ("16.12., 07:30",
    /// "Dec 16, 7:30 AM"), another year numeric. Everything it leaves out
    /// stands in the detail.
    static func shortRowTitle(_ date: Date, now: Date = .now, calendar: Calendar = HLWeekStart.bucketCalendar()) -> String {
        let day: String = if calendar.isDateInToday(date) {
            String(localized: "Today")
        } else if calendar.isDateInYesterday(date) {
            String(localized: "Yesterday")
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            HLDateFormat.shortDayMonth(date, calendar: calendar)
        } else {
            HLDateFormat.date(date, style: .numeric)
        }
        return HLRowDetail.joined([day, HLTimeFormat.time(date)]) ?? ""
    }

    /// The title of a summary row: the calendar week ("KW 45") or the month.
    static func summaryTitle(
        of section: MeasurementSection,
        now: Date = .now,
        calendar: Calendar = HLWeekStart.bucketCalendar()
    ) -> String? {
        switch section {
        case .day: nil
        case let .weeklySummary(start, _): weekHeader(start: start, calendar: calendar)
        case let .monthlySummary(start, _): monthLabel(start: start, now: now, calendar: calendar)
        }
    }
}
