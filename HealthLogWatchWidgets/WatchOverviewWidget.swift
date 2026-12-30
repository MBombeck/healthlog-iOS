import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Settings

/// One thing a slot of "My overview" can show: the next dose, a reading, a
/// ring, the mood, or the way into an entry.
struct WatchOverviewSlotEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Slot")
    static let defaultQuery = WatchOverviewSlotQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    /// Any id this build knows, so a placed widget keeps its slots. `nil` for
    /// one of a later version.
    init?(id: String, snapshot: WatchSnapshot?) {
        guard let title = WatchOverviewPlan.title(id, snapshot: snapshot) else { return nil }
        self.id = id
        self.title = title.name
        symbol = title.symbol
    }
}

struct WatchOverviewSlotQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WatchOverviewSlotEntity] {
        let snapshot = WatchSnapshotStore().read()
        return identifiers.compactMap { WatchOverviewSlotEntity(id: $0, snapshot: snapshot) }
    }

    func suggestedEntities() async throws -> [WatchOverviewSlotEntity] {
        let snapshot = WatchSnapshotStore().read() ?? .placeholder
        return WatchOverviewPlan.offered(snapshot).compactMap { WatchOverviewSlotEntity(id: $0, snapshot: snapshot) }
    }
}

/// The settings of "My overview". None is needed: it starts with the next
/// dose, the last reading and the health score.
struct WatchOverviewIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "My overview"
    static let description = IntentDescription("Medications, readings and rings at a glance. You choose what stands here.")

    @Parameter(title: "First slot")
    var first: WatchOverviewSlotEntity?

    @Parameter(title: "Second slot")
    var second: WatchOverviewSlotEntity?

    @Parameter(title: "Third slot")
    var third: WatchOverviewSlotEntity?

    init() {}

    var chosen: [String?] {
        [first?.id, second?.id, third?.id]
    }
}

// MARK: - Timeline

struct WatchOverviewEntry: TimelineEntry {
    let date: Date
    let content: WatchOverviewContent
}

struct WatchOverviewProvider: AppIntentTimelineProvider {
    func placeholder(in _: Context) -> WatchOverviewEntry {
        entry(for: WatchOverviewIntent(), source: .sample(now: Date()), date: Date())
    }

    /// Empty from watchOS 26 on, as in ``WatchRingsProvider``.
    func recommendations() -> [AppIntentRecommendation<WatchOverviewIntent>] {
        if #available(watchOS 26.0, *) { return [] }
        return [AppIntentRecommendation(intent: WatchOverviewIntent(), description: Text("My overview"))]
    }

    func snapshot(for configuration: WatchOverviewIntent, in context: Context) async -> WatchOverviewEntry {
        entry(for: configuration, source: .current(isPreview: context.isPreview, now: Date()), date: Date())
    }

    func timeline(for configuration: WatchOverviewIntent, in _: Context) async -> Timeline<WatchOverviewEntry> {
        let now = Date()
        let source = WatchWidgetSource.current(isPreview: false, now: now)
        return Timeline(
            entries: ([now] + source.doseMoments(after: now)).map { entry(for: configuration, source: source, date: $0) },
            policy: .atEnd
        )
    }

    private func entry(for configuration: WatchOverviewIntent, source: WatchWidgetSource, date: Date) -> WatchOverviewEntry {
        WatchOverviewEntry(date: date, content: .make(
            ids: WatchOverviewPlan.slots(chosen: configuration.chosen, snapshot: source.snapshot),
            snapshot: source.snapshot, frame: source.frame(at: date)
        ))
    }
}

// MARK: - Widget

struct WatchOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WatchWidgetKind.overview, intent: WatchOverviewIntent.self, provider: WatchOverviewProvider()
        ) { entry in
            WatchOverviewBlock(content: entry.content)
                .containerBackground(for: .widget) { WidgetBackdrop(surface: .overview) }
                // A tap beside the slots.
                .widgetURL(entry.content.slots.first?.link)
        }
        .configurationDisplayName(LocalizedStringResource("My overview"))
        .description(LocalizedStringResource("Medications, readings and rings at a glance. You choose what stands here."))
        .supportedFamilies([.accessoryRectangular])
    }
}
