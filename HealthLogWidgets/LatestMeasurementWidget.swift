import SwiftUI
import WidgetKit

/// **"My value"**: one reading of the person's choice on the Home and Lock
/// Screen, the counterpart of the Watch's widget of the same name (#369).
///
/// Shows the metric title, its value and unit as the app formats them (see
/// `WidgetSnapshot.LatestMeasurement.make`, the string of the dashboard tile),
/// when it was taken, and its trend where there is room. It reads the App Group
/// snapshot only: no network in the widget process, nothing worked out here.
///
/// Three settings, none required: the metric ("last recorded" without one),
/// the look, and where a tap leads. The kind and the families are the ones the
/// widget had as "Latest measurement", so a placed one keeps its place, its
/// reading and its look.
struct LatestMeasurementWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WidgetKind.latestMeasurement,
            intent: MeasurementWidgetIntent.self,
            provider: LatestMeasurementProvider()
        ) { entry in
            MyValueWidgetBody(entry: entry)
                .containerBackground(LAColor.surface, for: .widget)
        }
        .configurationDisplayName(Text("widget.latest_measurement.title"))
        .description(Text("widget.metric.description"))
        .supportedFamilies([
            .systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
            .accessoryCircular, .accessoryRectangular, .accessoryInline
        ])
    }
}

// MARK: - Timeline entry + provider

/// Reads the App Group snapshot. The latest reading only changes when the app
/// loads/captures a measurement (app-driven `reloadTimelines`); the relative
/// timestamp drifts on its own, so the timeline reloads on a modest periodic
/// backstop so "vor 2 Std." stays roughly honest without burning the budget.
struct LatestMeasurementProvider: AppIntentTimelineProvider {
    private let store: WidgetSnapshotStore

    init(store: WidgetSnapshotStore = WidgetSnapshotStore()) {
        self.store = store
    }

    func placeholder(in _: Context) -> LatestMeasurementEntry {
        LatestMeasurementEntry(date: .now, latest: nil)
    }

    /// No preset configurations on iPhone and iPad: there the person picks the
    /// metric in the widget's edit sheet. Building an `AppIntentRecommendation`
    /// in this extension trapped inside WidgetKit (EXC_BREAKPOINT on every
    /// timeline load, 18.11.2026), which took the whole extension down.
    func recommendations() -> [AppIntentRecommendation<MeasurementWidgetIntent>] {
        []
    }

    func snapshot(for configuration: MeasurementWidgetIntent, in _: Context) async -> LatestMeasurementEntry {
        entry(for: configuration, now: .now)
    }

    func timeline(for configuration: MeasurementWidgetIntent, in _: Context) async -> Timeline<LatestMeasurementEntry> {
        let now = Date.now
        // An entry at midnight, so a clock time turns into "yesterday" with it.
        let midnight = Calendar.current.nextDate(
            after: now, matching: DateComponents(hour: 0, minute: 0), matchingPolicy: .nextTime
        )
        // Reload hourly so the relative-time line stays roughly current even if
        // the app never opens (the next-dose backstop cadence, reused).
        return Timeline(
            entries: [now, midnight].compactMap(\.self).map { entry(for: configuration, now: $0) },
            policy: .after(now.addingTimeInterval(60 * 60))
        )
    }

    private func entry(for configuration: MeasurementWidgetIntent, now: Date) -> LatestMeasurementEntry {
        let snapshot = store.readForDisplay() ?? .placeholder
        let choice = configuration.choice
        // Resolved again here: the stored setting is as old as its last edit.
        let picked = choice.map { MeasurementMetricEntity(id: $0, snapshot: snapshot) }
        var resolved = WidgetMetricSelection.resolve(snapshot: snapshot, choice: choice, pickedTitle: picked?.title, now: now)
        let isModuleOff = choice.map { ModuleStateMirror().isValueOff($0) } ?? false
        if isModuleOff {
            resolved = .init(reading: nil, trend: [], followsLatest: false)
        } else if choice == WidgetValueChoice.mood {
            resolved = mood(resolved, now: now)
        }
        var entry = LatestMeasurementEntry(
            date: now, resolved: resolved, pickedTitle: picked?.title, timeFormatRaw: snapshot.timeFormatRaw
        )
        entry.choice = choice
        entry.pickedSymbol = picked?.symbol
        entry.look = configuration.look
        entry.tap = configuration.tap
        entry.isModuleOff = isModuleOff
        entry.emptyText = isModuleOff ? String(localized: "widget.value.off") : String(localized: "widget.value.none")
        if let choice, WidgetValueChoice.isNamePrivate(choice) {
            entry.generalTitle = String(localized: "widget.value.own_name")
        }
        return entry
    }

    /// The mood in the mood widget's own words, a tap on one of its faces
    /// included. An entry of an earlier day stays and says its day.
    private func mood(_ resolved: WidgetMetricSelection.Resolved, now: Date) -> WidgetMetricSelection.Resolved {
        guard let mood = MoodProvider(store: store).entry(now: now).recentMood else {
            return .init(reading: nil, trend: [], followsLatest: false)
        }
        return .init(
            reading: WidgetSnapshot.LatestMeasurement(
                kindRaw: WidgetValueChoice.mood, title: String(localized: "widget.mood.header"),
                formattedValue: MoodGlyph.name(for: mood.score), unit: "", symbol: MoodGlyph.symbol(for: mood.score),
                recordedAt: mood.loggedAt
            ),
            trend: resolved.trend,
            followsLatest: false
        )
    }
}

// MARK: - View

/// The reading, or the calm switched-off state of its module.
private struct MyValueWidgetBody: View {
    @Environment(\.widgetFamily) private var family
    let entry: LatestMeasurementEntry

    var body: some View {
        if entry.isModuleOff, family != .accessoryInline {
            WidgetModuleOffState(
                module: entry.choice.flatMap(WidgetValueChoice.module(of:)).flatMap(ModuleKey.from(wireKey:)) ?? .mood,
                title: Text(entry.pickedTitle ?? ""), symbol: entry.pickedSymbol ?? WidgetValueChoice.emptySymbol,
                surface: .latestMeasurement
            )
        } else {
            LatestMeasurementWidgetView(entry: entry)
        }
    }
}
