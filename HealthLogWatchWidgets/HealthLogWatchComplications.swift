import SwiftUI
import WidgetKit

// MARK: - HealthLog watch complications

//
// **Watch-face complications.**
// Glanceable next-due dose + today's compliance, the Personal Health Score
// ring, and the latest measurement on the watch face. Each reads the
// `WatchSnapshot` the watch app persists into the shared App Group container
// (`WatchSnapshotStore`), which the app keeps fresh from the phone's
// WatchConnectivity push — so the complications are offline-safe and never do a
// network round-trip. What they draw are the blocks the iPhone draws
// (`HealthLog/WidgetShared/WidgetBlocks.swift`), filled by `WatchWidgetContent`.

@main
struct HealthLogWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextDoseComplication()
        HealthScoreComplication()
        LatestMeasurementComplication()
    }
}

// MARK: - Deep links (open the WATCH app to the matching tab)

enum WatchComplicationDeepLink {
    static let nextDose = URL(string: "healthlog://medications")
    static let measurement = URL(string: "healthlog://measure")
    /// The watch has no in-app score surface; tapping the score ring opens the
    /// app to its default (Medications) view rather than a dead link.
    static let healthScore = URL(string: "healthlog://medications")
}

// MARK: - Next dose + today's compliance

struct NextDoseEntry: TimelineEntry {
    /// What the complication says from here on
    /// (``WatchSnapshot/doseGlance(now:calendar:tracker:)``, the phone
    /// widget's rule), counts and pending taps included.
    let frame: WatchDoseFrame
    /// The iPhone has sent nothing yet, or signed out.
    var isEmpty = false

    var date: Date {
        frame.date
    }

    /// Lifts the complication in the Smart Stack around the dose's slot.
    var relevance: TimelineEntryRelevance? {
        TimelineEntryRelevance(score: NextDoseRelevance.relevance(for: frame.dose?.scheduledAt, now: date))
    }
}

struct NextDoseProvider: TimelineProvider {
    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(frame: WatchSnapshot.placeholder.doseFrame(at: Date(), tracker: WatchDoseTracker()))
    }

    func getSnapshot(in _: Context, completion: @escaping (NextDoseEntry) -> Void) {
        let (snapshot, tracker) = stored
        completion(NextDoseEntry(frame: snapshot.doseFrame(at: Date(), tracker: tracker), isEmpty: snapshot.isCleared))
    }

    /// #366: every moment something changes has its own entry (a window
    /// opens, a dose comes due, midnight, the snapshot's age), and the watch
    /// app reloads on a change. Reading the same file every 15 minutes only
    /// spent the day's reloads.
    func getTimeline(in _: Context, completion: @escaping (Timeline<NextDoseEntry>) -> Void) {
        let (snapshot, tracker) = stored
        let frames = snapshot.doseFrames(
            from: Date(), tracker: tracker, offsets: [-NextDoseRelevance.leadWindow, NextDoseRelevance.trailWindow]
        )
        completion(Timeline(entries: frames.map { NextDoseEntry(frame: $0) }, policy: .atEnd))
    }

    /// The phone's snapshot and what was tapped on the wrist since (F8).
    private var stored: (snapshot: WatchSnapshot, tracker: WatchDoseTracker) {
        (WatchSnapshotStore().read() ?? .placeholder, WatchLocalStore.doses.read() ?? WatchDoseTracker())
    }
}

struct NextDoseComplication: Widget {
    let kind = WatchWidgetKind.nextDose

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchGalleryProvider(base: NextDoseProvider()) { entry in
            entry.isEmpty ? NextDoseEntry(frame: WatchWidgetSample.doseFrame(now: entry.date)) : nil
        }) { entry in
            NextDoseComplicationView(frame: entry.frame)
                .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchNextDose) }
                .widgetURL(WatchComplicationDeepLink.nextDose)
        }
        // Localized via the widget extension's own Localizable.xcstrings (the
        // gallery name/description render English-only otherwise for DE).
        .configurationDisplayName(LocalizedStringResource("Next dose"))
        .description(LocalizedStringResource("Your next medication dose and today's adherence."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryInline,
            .accessoryRectangular
        ])
    }
}

private struct NextDoseComplicationView: View {
    @Environment(\.widgetFamily) private var family
    /// What to say at the ENTRY's time. WidgetKit draws every entry ahead of
    /// time, so the view must not ask for the current time itself.
    let frame: WatchDoseFrame

    private var size: WatchDoseBlock.Size {
        switch family {
        case .accessoryInline: .inline
        case .accessoryCorner: .corner
        case .accessoryRectangular: .rectangular
        default: .circular
        }
    }

    var body: some View {
        WatchDoseBlock(frame: frame, size: size)
    }
}

// MARK: - Personal Health Score ring

struct HealthScoreEntry: TimelineEntry {
    let date: Date
    let glance: WatchSnapshot.HealthScoreGlance?
}

struct HealthScoreProvider: TimelineProvider {
    func placeholder(in _: Context) -> HealthScoreEntry {
        HealthScoreEntry(date: Date(), glance: nil)
    }

    func getSnapshot(in _: Context, completion: @escaping (HealthScoreEntry) -> Void) {
        completion(HealthScoreEntry(date: Date(), glance: WatchSnapshotStore().read()?.healthScore))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<HealthScoreEntry>) -> Void) {
        let glance = WatchSnapshotStore().read()?.healthScore
        let now = Date()
        // Only midnight changes what the score says; the app reloads the rest.
        let entries = [now, WatchValueDate.nextChange(after: now)].map { HealthScoreEntry(date: $0, glance: glance) }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct HealthScoreComplication: Widget {
    let kind = WatchWidgetKind.healthScore

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchGalleryProvider(base: HealthScoreProvider()) { entry in
            entry.glance == nil
                ? HealthScoreEntry(date: entry.date, glance: WatchWidgetSample.snapshot(now: entry.date).healthScore)
                : nil
        }) { entry in
            HealthScoreComplicationView(content: WatchWidgetContent.score(entry.glance, now: entry.date))
                .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchHealthScore) }
                .widgetURL(WatchComplicationDeepLink.healthScore)
        }
        .configurationDisplayName(LocalizedStringResource("Health score"))
        .description(LocalizedStringResource("Your latest Personal Health Score."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner
        ])
    }
}

private struct HealthScoreComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let content: WidgetRingContent

    var body: some View {
        WidgetSmallRing(
            content: content,
            form: family == .accessoryCorner ? .corner : .circular,
            surface: .watchHealthScore
        )
    }
}

// MARK: - Latest measurement

struct LatestMeasurementEntry: TimelineEntry {
    let date: Date
    let measurement: WatchSnapshot.LatestMeasurement?
}

struct LatestMeasurementProvider: TimelineProvider {
    func placeholder(in _: Context) -> LatestMeasurementEntry {
        LatestMeasurementEntry(date: Date(), measurement: nil)
    }

    func getSnapshot(in _: Context, completion: @escaping (LatestMeasurementEntry) -> Void) {
        completion(LatestMeasurementEntry(date: Date(), measurement: WatchSnapshotStore().read()?.latestMeasurement))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<LatestMeasurementEntry>) -> Void) {
        let measurement = WatchSnapshotStore().read()?.latestMeasurement
        let now = Date()
        // At midnight "19:40" becomes "yesterday 19:40"; the app reloads the
        // rest.
        let entries = [now, WatchValueDate.nextChange(after: now)].map {
            LatestMeasurementEntry(date: $0, measurement: measurement)
        }
        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

struct LatestMeasurementComplication: Widget {
    let kind = WatchWidgetKind.latestMeasurement

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WatchGalleryProvider(base: LatestMeasurementProvider()) { entry in
            entry.measurement == nil
                ? LatestMeasurementEntry(
                    date: entry.date, measurement: WatchWidgetSample.snapshot(now: entry.date).latestMeasurement
                )
                : nil
        }) { entry in
            LatestMeasurementComplicationView(content: WatchWidgetContent.reading(entry.measurement, now: entry.date))
                .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchLatestMeasurement) }
                .widgetURL(WatchComplicationDeepLink.measurement)
        }
        .configurationDisplayName(LocalizedStringResource("Latest measurement"))
        .description(LocalizedStringResource("Your most recent measurement reading."))
        .supportedFamilies([
            .accessoryCircular,
            .accessoryRectangular
        ])
    }
}

private struct LatestMeasurementComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let content: WidgetReadingContent?

    var body: some View {
        WidgetReadingBlock(
            content: content,
            emptyText: WatchWidgetWords().noMeasurements,
            form: family == .accessoryRectangular ? .rectangular : .circular,
            surface: .watchLatestMeasurement
        )
    }
}
