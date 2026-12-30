import Foundation

/// The logic behind the two "latest value" intents, without the App-Intents
/// runtime: the read, the reading it finds, and one answer for every way it
/// can end. No answer rates a value; it says value, unit and time.
enum LatestValue {
    struct Reading: Equatable {
        /// Formatted like the measurement widget, with the seven-day trend.
        let glance: WidgetSnapshot.MetricGlance
        /// In the account's unit; systolic for blood pressure.
        let value: Double
        let diastolic: Double?
    }

    enum Outcome: Equatable {
        case signedOut
        case moduleOff(ModuleKey)
        case found(Reading)
        /// The account has no reading of this kind.
        case empty(title: String)
        /// The custom metric is gone or switched off.
        case customMetric(LogCustomMetricValue.Outcome)
        case unavailable
    }

    static let trendDays = 7
    /// Enough rows for the newest reading and a few days of a kind logged by
    /// hand. The days a dense kind lacks come from the stored glance.
    static let pageLimit = 100

    @MainActor
    static func run(
        kind: MetricKind,
        deps: IntentDependencies.Resolved,
        stored: [WidgetSnapshot.MetricGlance],
        modules: ModuleStateMirror = ModuleStateMirror(),
        now: Date = .now
    ) async -> Outcome {
        guard IntentDependencies.isSignedIn(deps) else { return .signedOut }
        if kind == .glucose, modules.isOff(.glucose) { return .moduleOff(.glucose) }
        do {
            let rows = try await deps.measurementsRepo.recent(kind: kind, limit: pageLimit)
            guard let reading = reading(rows: rows, units: deps.units(), stored: stored, now: now) else {
                return .empty(title: String(localized: kind.descriptor.title))
            }
            return .found(reading)
        } catch {
            return .unavailable
        }
    }

    @MainActor
    static func run(
        metric: CustomMetricEntity,
        deps: IntentDependencies.Resolved,
        now: Date = .now
    ) async -> Outcome {
        guard IntentDependencies.isSignedIn(deps) else { return .signedOut }
        do {
            let entries = try await deps.customMetricsRepo.entries(metricID: metric.id, limit: pageLimit).entries
            guard let reading = reading(entries: entries, metric: metric, now: now) else {
                return .empty(title: title(of: metric))
            }
            return .found(reading)
        } catch let error as HLError {
            let refusal = LogCustomMetricValue.outcome(for: error)
            return refusal == .metricGone || refusal == .disabled ? .customMetric(refusal) : .unavailable
        } catch {
            return .unavailable
        }
    }

    /// The newest of `rows` with its trend. `stored` are the glances the app
    /// keeps for the widgets.
    static func reading(
        rows: [Measurement],
        units: UnitPreferences,
        stored: [WidgetSnapshot.MetricGlance],
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Reading? {
        guard let newest = rows.max(by: { $0.recordedAt < $1.recordedAt }),
              let fresh = WidgetSnapshot.MetricGlance.makeAll(from: rows, units: units, calendar: calendar)
              .first(where: { $0.kindRaw == newest.kind.rawValue }) else { return nil }
        let glance = WidgetSnapshot.MetricGlance.merged(
            stored: stored.filter { $0.kindRaw == fresh.kindRaw },
            fresh: [fresh],
            pageMayBeTruncated: true,
            calendar: calendar
        ).first ?? fresh
        var diastolic: Double?
        if case let .bloodPressure(_, dia) = newest.value { diastolic = units.displayValue(dia, kind: newest.kind) }
        return Reading(
            glance: glance.lastDays(trendDays, now: now, calendar: calendar),
            value: units.displayValue(newest.primaryValue, kind: newest.kind),
            diastolic: diastolic
        )
    }

    static func reading(
        entries: [CustomMetricEntryDTO],
        metric: CustomMetricEntity,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Reading? {
        typealias Point = WidgetSnapshot.MetricGlance.TrendPoint
        let dated = entries.compactMap { entry -> (unit: String, point: Point)? in
            guard let value = entry.value, value.isFinite,
                  let at = APNsPayload.parseISO8601(entry.measuredAt) else { return nil }
            return (entry.unit, Point(date: at, value: value))
        }.sorted { $0.point.date < $1.point.date }
        guard let newest = dated.last else { return nil }
        // Later readings overwrite earlier ones, so each day keeps its last.
        var byDay: [Date: Point] = [:]
        // A renamed unit starts a new line: old values are on another scale.
        for item in dated where item.unit == newest.unit {
            byDay[calendar.startOfDay(for: item.point.date)] = item.point
        }
        let glance = WidgetSnapshot.MetricGlance(
            kindRaw: metric.id,
            title: title(of: metric),
            symbol: "slider.horizontal.3",
            formattedValue: CustomMetricFormat.number(newest.point.value, decimals: metric.decimals),
            unit: newest.unit,
            recordedAt: newest.point.date,
            trend: byDay.values.sorted { $0.date < $1.date }
        )
        return Reading(
            glance: glance.lastDays(trendDays, now: now, calendar: calendar),
            value: newest.point.value,
            diastolic: nil
        )
    }

    /// What the snippet shows after a save: the saved value on the line the
    /// app already stored. No request, so a save never waits for its picture.
    /// Whoever holds a locked iPhone sees the value just said, no history.
    static func savedGlance(
        _ measurement: Measurement,
        units: UnitPreferences,
        stored: [WidgetSnapshot.MetricGlance],
        isLocked: Bool,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> WidgetSnapshot.MetricGlance? {
        reading(rows: [measurement], units: units, stored: isLocked ? [] : stored, now: now, calendar: calendar)?.glance
    }

    @MainActor
    static func savedGlance(_ measurement: Measurement, units: UnitPreferences) -> WidgetSnapshot.MetricGlance? {
        savedGlance(
            measurement,
            units: units,
            stored: storedGlances(),
            isLocked: IntentMedicationNamePrivacy.isDeviceLocked()
        )
    }

    static func storedGlances(_ store: WidgetSnapshotStore = WidgetSnapshotStore()) -> [WidgetSnapshot.MetricGlance] {
        store.read()?.metricGlances ?? []
    }

    /// An entity that no list could name still answers.
    private static func title(of metric: CustomMetricEntity) -> String {
        metric.name.isEmpty ? String(localized: "Custom metric") : metric.name
    }
}

private extension WidgetSnapshot.MetricGlance {
    func lastDays(_ days: Int, now: Date, calendar: Calendar) -> Self {
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: 1 - days, to: today) else { return self }
        return Self(
            kindRaw: kindRaw, title: title, symbol: symbol, formattedValue: formattedValue, unit: unit,
            recordedAt: recordedAt, trend: trend.filter { $0.date >= first }
        )
    }
}

extension LatestValue.Outcome {
    var reading: LatestValue.Reading? {
        guard case let .found(reading) = self else { return nil }
        return reading
    }

    var resource: LocalizedStringResource {
        switch self {
        case .signedOut:
            return LogCustomMetricValue.Outcome.signedOut.resource
        case let .moduleOff(module):
            return IntentCopy.moduleOffResource(module)
        case let .customMetric(outcome):
            return outcome.resource
        case let .found(reading):
            let glance = reading.glance
            let shown = glance.unit.isEmpty ? glance.formattedValue : "\(glance.formattedValue) \(glance.unit)"
            let time = glance.recordedAt.formatted(date: .long, time: .shortened)
            return LocalizedStringResource(
                "intents.latestValue.answer",
                defaultValue: "\(glance.title): \(shown), \(time).",
                comment: "AppIntents, latest value: metric name, value with unit, date and time. No rating."
            )
        case let .empty(title):
            return LocalizedStringResource(
                "intents.latestValue.empty",
                defaultValue: "There is no value for \(title) yet.",
                comment: "AppIntents, latest value: nothing recorded; the metric name"
            )
        case .unavailable:
            return LocalizedStringResource(
                "intents.latestValue.unavailable",
                defaultValue: "I couldn't look that up right now. Please try again in a moment.",
                comment: "AppIntents, latest value: the read failed"
            )
        }
    }
}
