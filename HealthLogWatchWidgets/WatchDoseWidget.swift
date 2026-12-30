import AppIntents
import SwiftUI
import WidgetKit

// The "Medications" widget of the Watch and its card in the Smart Stack
// (#368), with the "Take" button (#320). What both say is worked out
// in `WatchDoseFrames.swift`, put into entries in `WatchDoseTimeline.swift`
// and worded in `WatchWidgetContent.swift`.

/// The medications the iPhone sent.
enum DoseMedicationSource {
    static func medications() -> [(id: String, name: String)] {
        WatchSnapshotStore().read()?.extras?.medications?.map { ($0.id, $0.name) } ?? []
    }
}

// MARK: - The widget

/// From watchOS 26 on the widget has settings; there an empty list of
/// recommendations makes it configurable. Before that it stays as it was, so
/// nothing placed on a face changes.
struct DoseWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(frame: WatchSnapshot.placeholder.doseFrame(at: Date(), tracker: WatchDoseTracker()))
    }

    func recommendations() -> [AppIntentRecommendation<DoseWidgetIntent>] {
        []
    }

    func snapshot(for configuration: DoseWidgetIntent, in context: Context) async -> NextDoseEntry {
        let entry = entries(for: configuration).first ?? placeholder(in: context)
        return WatchWidgetSample.shown(entry, isPreview: context.isPreview, sample: Self.sample)
    }

    func timeline(for configuration: DoseWidgetIntent, in _: Context) async -> Timeline<NextDoseEntry> {
        Timeline(entries: entries(for: configuration), policy: .atEnd)
    }

    private func entries(for configuration: DoseWidgetIntent) -> [NextDoseEntry] {
        WatchDoseTimeline.stored().entries(
            show: configuration.show == .taken ? .taken : .next, medicationID: configuration.medicationID,
            takesDirectly: configuration.takesDirectly
        )
    }

    static func sample(_ entry: NextDoseEntry) -> NextDoseEntry? {
        entry.isEmpty ? NextDoseEntry(frame: WatchWidgetSample.doseFrame(now: entry.date), setting: entry.setting) : nil
    }
}

struct NextDoseProvider: TimelineProvider {
    func placeholder(in _: Context) -> NextDoseEntry {
        NextDoseEntry(frame: WatchSnapshot.placeholder.doseFrame(at: Date(), tracker: WatchDoseTracker()))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextDoseEntry) -> Void) {
        completion(WatchDoseTimeline.stored().entries().first ?? placeholder(in: context))
    }

    func getTimeline(in _: Context, completion: @escaping (Timeline<NextDoseEntry>) -> Void) {
        completion(Timeline(entries: WatchDoseTimeline.stored().entries(), policy: .atEnd))
    }
}

struct NextDoseComplication: Widget {
    let kind = WatchWidgetKind.nextDose

    // Two types behind one `some`: only explicit returns allow it.
    // swiftformat:disable redundantReturn
    var body: some WidgetConfiguration {
        if #available(watchOS 26.0, *) {
            return AppIntentConfiguration(kind: kind, intent: DoseWidgetIntent.self, provider: DoseWidgetProvider()) { entry in
                WatchDoseWidgetView(entry: entry)
            }
            .configurationDisplayName(LocalizedStringResource("widget.dose.title"))
            .description(LocalizedStringResource("widget.dose.description"))
            .supportedFamilies(Self.families)
        } else {
            return StaticConfiguration(
                kind: kind, provider: WatchGalleryProvider(base: NextDoseProvider(), sample: DoseWidgetProvider.sample)
            ) { entry in
                WatchDoseWidgetView(entry: entry)
            }
            .configurationDisplayName(LocalizedStringResource("Next dose"))
            .description(LocalizedStringResource("Your next medication dose and today's adherence."))
            .supportedFamilies(Self.families)
        }
    }

    // swiftformat:enable redundantReturn

    private static let families: [WidgetFamily] = [
        .accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular
    ]
}

private struct WatchDoseWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: NextDoseEntry

    private var size: WatchDoseSize {
        switch family {
        case .accessoryInline: .inline
        case .accessoryCorner: .corner
        case .accessoryRectangular: .rectangular
        default: .circular
        }
    }

    var body: some View {
        // WidgetKit draws every entry ahead of time, so the view says what
        // holds at the entry's time and never asks for the current one.
        WatchDoseBlock(frame: entry.frame, size: size, setting: entry.setting) {
            if let dose = entry.takes {
                WatchTakeButton(dose: dose, isArmed: entry.setting.isArmed, takesInPlace: entry.takesInPlace)
            }
        }
        .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchNextDose) }
        .widgetURL(WatchComplicationDeepLink.nextDose)
    }
}

/// "Take" beside the dose: one tap asks, the second one takes. In the card
/// and before watchOS 27 the button opens the app on the choice, where the
/// second tap is.
private struct WatchTakeButton: View {
    let dose: WatchFaceDose
    let isArmed: Bool
    let takesInPlace: Bool

    var body: some View {
        Group {
            if #available(watchOS 27.0, *), takesInPlace {
                if isArmed {
                    Button(intent: WatchTakeDoseIntent(dose)) { glyph }
                } else {
                    Button(intent: WatchArmDoseIntent(dose)) { glyph }
                }
            } else {
                Button(intent: WatchChooseDoseIntent(dose)) { glyph }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(isArmed ? "la.med.action.taken.confirm" : "med.dose.action.take"))
    }

    private var glyph: some View {
        WidgetTakeGlyph(isArmed: isArmed, surface: .watchNextDose)
    }
}

// MARK: - The card (watchOS 26)

/// The doses one card is for. The system hands it back with the window.
struct DoseNowIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.dose.now.title"
    static let isDiscoverable = false

    @Parameter(title: "widget.dose.show.next")
    var time: Date?

    init() {}

    init(time: Date) {
        self.time = time
    }
}

@available(watchOS 26.0, *)
extension NextDoseEntry: RelevanceEntry {}

@available(watchOS 26.0, *)
struct DoseNowProvider: RelevanceEntriesProvider {
    func relevance() async -> WidgetRelevance<DoseNowIntent> {
        let stored = WatchDoseTimeline.stored()
        return WidgetRelevance(stored.snapshot.doseWindows(after: Date(), tracker: stored.tracker).map { window in
            WidgetRelevanceAttribute(
                configuration: DoseNowIntent(time: window.time), context: .date(interval: window.interval, kind: .scheduled)
            )
        })
    }

    func entry(configuration: DoseNowIntent, context: Context) async throws -> NextDoseEntry {
        let placed = await ((try? WidgetCenter.shared.currentConfigurations()) ?? [])
            .filter { $0.kind == WatchWidgetKind.nextDose }
            .compactMap { $0.widgetConfigurationIntent(of: DoseWidgetIntent.self) }
            .map { WatchDoseTimeline.PlacedWidget(show: $0.show == .taken ? .taken : .next, takesDirectly: $0.takesDirectly) }
        let entry = WatchDoseTimeline.stored().card(for: configuration.time, placed: placed)
        return WatchWidgetSample.shown(entry, isPreview: context.isPreview, sample: DoseWidgetProvider.sample)
    }

    func placeholder(context _: Context) -> NextDoseEntry {
        NextDoseEntry(frame: WatchSnapshot.placeholder.doseFrame(at: Date(), tracker: WatchDoseTracker()))
    }
}

/// Comes up by itself from half an hour before a dose to an hour after, and
/// takes the place of the widget meanwhile, so a dose never stands there twice.
@available(watchOS 26.0, *)
struct DoseNowCard: Widget {
    var body: some WidgetConfiguration {
        RelevanceConfiguration(kind: WatchWidgetKind.doseNow, provider: DoseNowProvider()) { entry in
            WatchDoseWidgetView(entry: entry)
        }
        .configurationDisplayName(LocalizedStringResource("widget.dose.now.title"))
        .description(LocalizedStringResource("widget.dose.now.description"))
        .associatedKind(WatchWidgetKind.nextDose)
    }
}
