import Foundation

// What "My value" can show besides the server's own kinds (#369): the
// metrics the person defined and the mood, as glances of the same shape.

extension WidgetSnapshot.MetricGlance {
    /// How far back a stored trend reaches, in days with a value.
    static let maxPersonalPoints = 14
    /// More metrics of their own than this nobody picks from in a list.
    static let maxOwnMetrics = 24

    /// A metric the person defined: the newest value with its own unit, and
    /// one point per day. `nil` without a value: only what has data is offered.
    static func own(
        id: String,
        name: String,
        decimals: Int?,
        entries: [CustomMetricEntryDTO],
        calendar: Calendar = .current
    ) -> (glance: WidgetSnapshot.MetricGlance, value: Double)? {
        let dated = entries.compactMap { entry -> (unit: String, point: TrendPoint)? in
            guard let value = entry.value, value.isFinite,
                  let at = APNsPayload.parseISO8601(entry.measuredAt) else { return nil }
            return (entry.unit, TrendPoint(date: at, value: value))
        }.sorted { $0.point.date < $1.point.date }
        guard let newest = dated.last else { return nil }
        // Later readings overwrite earlier ones, so each day keeps its last.
        var byDay: [Date: TrendPoint] = [:]
        // A renamed unit starts a new line: old values are on another scale.
        for item in dated where item.unit == newest.unit {
            byDay[calendar.startOfDay(for: item.point.date)] = item.point
        }
        return (
            WidgetSnapshot.MetricGlance(
                kindRaw: id, title: name, symbol: WidgetValueChoice.ownSymbol,
                formattedValue: CustomMetricFormat.number(newest.point.value, decimals: decimals), unit: newest.unit,
                recordedAt: newest.point.date, trend: byDay.values.sorted { $0.date < $1.date }
            ),
            newest.point.value
        )
    }

    /// The person's own metrics that have a value, in the order of their list.
    ///
    /// The list carries the newest value of each metric; the values behind it
    /// are only there once the metric's page was opened (`loaded`). Without
    /// them the days already `stored` stay, up to that newest value: a later
    /// one is not on the server any more. A value entered offline is loaded
    /// alone and only adds its day.
    static func ownMetrics(
        _ metrics: [CustomMetricDTO],
        loaded: (String) -> [CustomMetricEntryDTO],
        stored: [WidgetSnapshot.MetricGlance],
        calendar: Calendar = .current
    ) -> [WidgetSnapshot.MetricGlance] {
        metrics.compactMap { metric -> WidgetSnapshot.MetricGlance? in
            let id = WidgetValueChoice.own(metric.id)
            let latest = metric.latest.map {
                CustomMetricEntryDTO(id: "latest", customMetricId: metric.id, value: $0.value, unit: $0.unit, measuredAt: $0.measuredAt)
            }
            let entries = loaded(metric.id)
            guard let fresh = own(
                id: id, name: metric.name, decimals: metric.decimals, entries: entries + [latest].compactMap(\.self), calendar: calendar
            )?.glance else { return nil }
            let hasPage = entries.contains { !$0.isWaitingForServer }
            let known = hasPage ? [] : stored.first { $0.kindRaw == id && $0.unit == fresh.unit }?.trend ?? []
            let newestKnown = metric.latest.flatMap { APNsPayload.parseISO8601($0.measuredAt) } ?? fresh.recordedAt
            var byDay: [Date: TrendPoint] = [:]
            for point in known.filter({ $0.date <= newestKnown }) + fresh.trend {
                byDay[calendar.startOfDay(for: point.date)] = point
            }
            return fresh.with(trend: Array(byDay.values.sorted { $0.date < $1.date }.suffix(maxPersonalPoints)))
        }
        .prefix(maxOwnMetrics).map(\.self)
    }

    /// The mood: the newest level (1 to 5) this build can name, one point per
    /// day. The level is the value; each widget puts it into its own words.
    static func mood(_ entries: [MoodEntry], calendar: Calendar = .current) -> WidgetSnapshot.MetricGlance? {
        guard let newest = MoodEntry.latestNameable(entries) else { return nil }
        var byDay: [Date: TrendPoint] = [:]
        for entry in entries.sorted(by: { $0.recordedAt < $1.recordedAt }) {
            guard let score = MoodEntry.latestNameable([entry])?.score else { continue }
            byDay[calendar.startOfDay(for: entry.recordedAt)] = TrendPoint(date: entry.recordedAt, value: Double(score))
        }
        return WidgetSnapshot.MetricGlance(
            kindRaw: WidgetValueChoice.mood, title: "", symbol: WidgetValueChoice.moodSymbol(newest.score),
            formattedValue: "\(newest.score)", unit: "", recordedAt: newest.entry.recordedAt,
            trend: Array(byDay.values.sorted { $0.date < $1.date }.suffix(maxPersonalPoints))
        )
    }

    private func with(trend: [TrendPoint]) -> Self {
        Self(
            kindRaw: kindRaw, title: title, symbol: symbol, formattedValue: formattedValue, unit: unit,
            recordedAt: recordedAt, trend: trend
        )
    }
}
