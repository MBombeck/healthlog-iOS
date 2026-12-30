import Foundation

/// **Which reading the measurement widget shows for its configuration.**
///
/// The widget was a fixed "last recorded" glance. It now lets the person pick a
/// metric, and the old behaviour is the choice "Zuletzt erfasst": no choice, or
/// the explicit ``latestToken``, resolves to exactly the single reading the
/// snapshot has always carried, so a widget placed before the update keeps
/// showing the same thing.
public enum WidgetMetricSelection {
    /// The id of the "Zuletzt erfasst" choice.
    public static let latestToken = "latest"
    /// The id of the "Schritte heute" choice: the total of the day, never one
    /// sample (#378).
    public static let stepsTodayToken = "stepsToday"

    public struct Resolved: Equatable, Sendable {
        /// The reading to paint, or `nil` when there is nothing to show.
        public let reading: WidgetSnapshot.LatestMeasurement?
        /// One point per day, oldest first. Empty when no trend is known.
        public let trend: [WidgetSnapshot.MetricGlance.TrendPoint]
        /// `true` for "Zuletzt erfasst". The existing layouts then stay as they
        /// were, with no trend drawn into them.
        public let followsLatest: Bool

        /// The trend only counts as a line from two points on.
        public var drawsTrend: Bool {
            trend.count >= 2
        }
    }

    /// The day's steps, as the reading "Steps today". A total of an earlier
    /// day is no reading: it never stands as today's.
    private static func stepsToday(_ steps: WidgetStepsGlance?, title: String?, now: Date) -> Resolved {
        guard let steps, steps.isToday(now) else { return Resolved(reading: nil, trend: [], followsLatest: false) }
        let descriptor = MetricKind.steps.descriptor
        return Resolved(
            reading: WidgetSnapshot.LatestMeasurement(
                kindRaw: MetricKind.steps.rawValue,
                title: title ?? String(localized: descriptor.title),
                formattedValue: steps.total.formatted(),
                unit: "",
                symbol: WidgetRingKind.steps.symbol,
                recordedAt: steps.readAt
            ),
            trend: steps.trend,
            followsLatest: false
        )
    }

    /// - Parameter pickedTitle: the title of the picked metric, in the words
    ///   of the widget's own catalog.
    public static func resolve(
        snapshot: WidgetSnapshot,
        choice kindRaw: String?,
        pickedTitle: String? = nil,
        now: Date = .now
    ) -> Resolved {
        if kindRaw == stepsTodayToken { return stepsToday(snapshot.steps, title: pickedTitle, now: now) }
        guard let kindRaw, kindRaw != latestToken else {
            // A snapshot of an older version may still name a step sample
            // (#378): the newest reading of the glances stands in.
            let stored = snapshot.latestMeasurement
            let isDayTotal = stored.flatMap { MetricKind(rawValue: $0.kindRaw) }?.isCumulative == true
            let latest = isDayTotal ? snapshot.metricGlances.latestReading : stored
            let trend = latest.flatMap { latest in
                snapshot.metricGlances.first { $0.kindRaw == latest.kindRaw }?.trend
            } ?? []
            return Resolved(reading: latest, trend: trend, followsLatest: true)
        }
        let glances = snapshot.metricGlances + snapshot.personalGlances
        guard let glance = glances.first(where: { $0.kindRaw == kindRaw }) else {
            // The list is capped; the newest reading of all may still be it.
            // Any other metric stays away: a missing one says so (#369).
            let latest = snapshot.latestMeasurement
            return Resolved(reading: latest?.kindRaw == kindRaw ? latest : nil, trend: [], followsLatest: false)
        }
        return Resolved(reading: glance.latest, trend: glance.trend, followsLatest: false)
    }

    /// The widget families that differ in whether they draw a trend.
    public enum TrendFamily: Sendable {
        case small, medium, large, extraLarge
        case accessoryCircular, accessoryRectangular, accessoryInline
    }

    /// Whether a family draws the trend. Small and the Lock Screen rectangle
    /// draw it only for a picked metric, so a widget placed earlier keeps its
    /// look. The sizes with room for it draw it whenever a trend is known,
    /// for "Zuletzt erfasst" too (#378): one number alone left them empty.
    /// The circular and inline accessories have no room for one.
    ///
    /// `look` is the person's own word on it (#369): "value only" never
    /// draws the line, "with trend" draws it in every size with room for one.
    static func drawsTrend(in family: TrendFamily, resolved: Resolved, look: WidgetValueLook = .automatic) -> Bool {
        guard resolved.drawsTrend, look != .valueOnly else { return false }
        switch family {
        case .small, .accessoryRectangular: return look == .withTrend || !resolved.followsLatest
        case .medium, .large, .extraLarge: return true
        case .accessoryCircular, .accessoryInline: return false
        }
    }

    public typealias CurveSegment = WidgetTrendCurve.Segment

    /// ``WidgetTrendCurve/segments(_:)``.
    public static func monotoneSegments(_ points: [(x: Double, y: Double)]) -> [CurveSegment] {
        WidgetTrendCurve.segments(points)
    }

    /// ``WidgetTrendCurve/normalized(_:)`` of a stored trend.
    public static func normalized(
        _ trend: [WidgetSnapshot.MetricGlance.TrendPoint]
    ) -> [(x: Double, y: Double)] {
        WidgetTrendCurve.normalized(trend.map { (at: $0.date, value: $0.value) })
    }
}

public extension WidgetSnapshot.MetricGlance {
    /// Newest kinds first, capped, one glance per named non-cumulative kind.
    /// Cumulative kinds (steps and the other per-day totals) are left out: the
    /// recent page holds single samples of them, and a sample is not the day.
    static func makeAll(
        from recent: [Measurement],
        units: UnitPreferences = .standard,
        calendar: Calendar = .current,
        maxKinds: Int = 40,
        maxPoints: Int = 14
    ) -> [WidgetSnapshot.MetricGlance] {
        let named = recent.filter { !$0.kind.isUnknown && !$0.kind.isCumulative && $0.primaryValue.isFinite }
        let byKind = Dictionary(grouping: named, by: \.kind)
        let newestFirst = byKind.values
            .compactMap { rows -> [Measurement]? in
                rows.isEmpty ? nil : rows.sorted { $0.recordedAt > $1.recordedAt }
            }
            .sorted { $0[0].recordedAt > $1[0].recordedAt }
        return newestFirst.prefix(maxKinds).compactMap { rows in
            guard let latest = WidgetSnapshot.LatestMeasurement.make(from: rows[0], units: units) else { return nil }
            return WidgetSnapshot.MetricGlance(
                kindRaw: latest.kindRaw,
                title: latest.title,
                symbol: latest.symbol,
                formattedValue: latest.formattedValue,
                unit: latest.unit,
                recordedAt: latest.recordedAt,
                trend: dailyTrend(rows, calendar: calendar, maxPoints: maxPoints)
            )
        }
    }

    /// The last reading of each day, oldest first, at most `maxPoints` days.
    /// `rows` arrive newest first.
    private static func dailyTrend(
        _ rows: [Measurement],
        calendar: Calendar,
        maxPoints: Int
    ) -> [TrendPoint] {
        var seen = Set<Date>()
        var points: [TrendPoint] = []
        for row in rows {
            let day = calendar.startOfDay(for: row.recordedAt)
            guard seen.insert(day).inserted else { continue }
            points.append(TrendPoint(date: row.recordedAt, value: row.primaryValue))
            if points.count == maxPoints { break }
        }
        return points.reversed()
    }
}

public extension WidgetSnapshot.MetricGlance {
    /// The kinds that lost a reading between two loads of the newest page.
    ///
    /// A row that vanished was deleted unless it merely rolled off the end of a
    /// full page: those are older than everything still on the page. A deleted
    /// reading must not stay behind in a stored glance, so the caller drops the
    /// glance of every kind named here before it merges.
    static func deletedKinds(
        previous: [Measurement],
        current: [Measurement],
        pageLimit: Int = 400
    ) -> Set<String> {
        let currentIds = Set(current.map(\.id))
        let oldestShown = current.count >= pageLimit ? current.map(\.recordedAt).min() : nil
        return Set(previous.lazy.filter { row in
            guard !currentIds.contains(row.id) else { return false }
            guard let oldestShown else { return true }
            return row.recordedAt >= oldestShown
        }.map(\.kind.rawValue))
    }

    /// Folds the glances of a freshly loaded page into the ones already stored.
    ///
    /// The app only ever holds the newest page of readings (400 rows). On an
    /// account with many samples of one kind, a rarer kind such as weight is not
    /// on that page, and replacing the stored glances would drop it from the
    /// choice list and blank a widget showing it. So a page that may be cut off
    /// only replaces the kinds it contains and keeps the stored glance of every
    /// other kind. A complete page is the whole truth: a kind it lacks has no
    /// readings left and goes away. For a kind on both sides the trend days are
    /// united, the page's reading winning for a day both know.
    ///
    /// A kept kind is named anew: its stored name is in the language the app
    /// had when it was written, and a rare kind may not be on the page again.
    static func merged(
        stored: [WidgetSnapshot.MetricGlance],
        fresh: [WidgetSnapshot.MetricGlance],
        pageMayBeTruncated: Bool,
        discarding: Set<String> = [],
        calendar: Calendar = .current,
        maxKinds: Int = 40,
        maxPoints: Int = 14
    ) -> [WidgetSnapshot.MetricGlance] {
        guard pageMayBeTruncated else { return Array(fresh.prefix(maxKinds)) }
        let stored = stored.filter { !discarding.contains($0.kindRaw) }
        var result = fresh.map { glance -> WidgetSnapshot.MetricGlance in
            guard let old = stored.first(where: { $0.kindRaw == glance.kindRaw }) else { return glance }
            var byDay: [Date: TrendPoint] = [:]
            for point in old.trend + glance.trend {
                byDay[calendar.startOfDay(for: point.date)] = point
            }
            let united = byDay.values.sorted { $0.date < $1.date }.suffix(maxPoints)
            return WidgetSnapshot.MetricGlance(
                kindRaw: glance.kindRaw, title: glance.title, symbol: glance.symbol,
                formattedValue: glance.formattedValue, unit: glance.unit,
                recordedAt: glance.recordedAt, trend: Array(united)
            )
        }
        let freshKinds = Set(fresh.map(\.kindRaw))
        result += stored.filter { !freshKinds.contains($0.kindRaw) }.map { kept in
            let title = MetricKind(rawValue: kept.kindRaw).map { String(localized: $0.descriptor.title) }
            return WidgetSnapshot.MetricGlance(
                kindRaw: kept.kindRaw, title: title ?? kept.title, symbol: kept.symbol,
                formattedValue: kept.formattedValue, unit: kept.unit, recordedAt: kept.recordedAt, trend: kept.trend
            )
        }
        return Array(result.sorted { $0.recordedAt > $1.recordedAt }.prefix(maxKinds))
    }
}

public extension [WidgetSnapshot.MetricGlance] {
    /// "Last recorded" out of the stored glances (``LatestReadingRule``), for
    /// a page so full of step samples that no other reading is on it.
    var latestReading: WidgetSnapshot.LatestMeasurement? {
        LatestReadingRule.pick(self, kind: { MetricKind(rawValue: $0.kindRaw) ?? .unknown }, at: \.recordedAt)?.latest
    }
}
