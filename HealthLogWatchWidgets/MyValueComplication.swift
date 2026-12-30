import AppIntents
import SwiftUI
import WidgetKit

// MARK: - "My value" (#369)

//
// One reading of the wearer's choice, with the settings, the names and the
// order of the iPhone widget. The kind is the one of the former "Latest
// measurement", so a placed one stays; it carries no setting and keeps showing
// the last reading and opening the list of kinds.

/// One reading to choose from. The list is the one the iPhone sent.
struct WatchValueEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.metric.parameter")
    static let defaultQuery = WatchValueQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    /// Any id resolves, its data at hand or not. An id left out would empty
    /// the setting, and the face would show another reading without a word.
    init(id: String, snapshot: WatchSnapshot?) {
        let name = WatchValueName(choice: id, snapshot: snapshot)
        self.id = id
        title = name.title
        symbol = name.symbol
    }
}

struct WatchValueQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WatchValueEntity] {
        let snapshot = WatchSnapshotStore().read()
        return identifiers.map { WatchValueEntity(id: $0, snapshot: snapshot) }
    }

    func suggestedEntities() async throws -> ItemCollection<WatchValueEntity> {
        let snapshot = WatchSnapshotStore().read()
        let latest = WatchValueEntity(id: WidgetValueChoice.latest, snapshot: snapshot)
        return ItemCollection(sections: [ItemSection(items: [.init(latest)])] + (snapshot?.choosableValues ?? []).map { group in
            ItemSection(group.group.title, items: group.items.map { .init(WatchValueEntity(id: $0.id, snapshot: snapshot)) })
        })
    }

    func defaultResult() async -> WatchValueEntity? {
        WatchValueEntity(id: WidgetValueChoice.latest, snapshot: nil)
    }
}

struct WatchValueIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.latest_measurement.title"
    static let description = IntentDescription("widget.metric.description")

    @Parameter(title: "widget.metric.parameter")
    var metric: WatchValueEntity?

    @Parameter(title: "widget.value.look", default: .automatic)
    var look: WidgetValueLook

    @Parameter(title: "widget.value.tap", default: .log)
    var tap: WidgetValueTap

    init() {}

    /// `nil` for "last recorded".
    var choice: String? {
        guard let id = metric?.id, id != WidgetValueChoice.latest else { return nil }
        return id
    }
}

// MARK: - Timeline

struct MyValueEntry: TimelineEntry {
    let date: Date
    let glance: WatchValueGlance
    let link: URL?
}

struct MyValueProvider: AppIntentTimelineProvider {
    func placeholder(in _: Context) -> MyValueEntry {
        MyValueEntry(date: Date(), glance: WatchValueGlance(snapshot: nil, choice: nil, now: Date()), link: nil)
    }

    /// Always empty. That lets watchOS 26 offer the widget with its settings,
    /// and building an `AppIntentRecommendation` trapped inside WidgetKit on
    /// the iPhone (EXC_BREAKPOINT on every load, 18.11.2026), which took every
    /// widget of the extension down. An older watch gets
    /// ``MyValueStaticProvider`` instead.
    func recommendations() -> [AppIntentRecommendation<WatchValueIntent>] {
        []
    }

    func snapshot(for configuration: WatchValueIntent, in context: Context) async -> MyValueEntry {
        current(configuration, isPreview: context.isPreview)
    }

    func timeline(for configuration: WatchValueIntent, in _: Context) async -> Timeline<MyValueEntry> {
        timeline(configuration)
    }

    fileprivate func current(_ configuration: WatchValueIntent, isPreview: Bool) -> MyValueEntry {
        let now = Date()
        let stored = WatchSnapshotStore().read()
        // The gallery shows an example until there is something to show.
        let shown = isPreview && stored?.latestMeasurement == nil ? WatchWidgetSample.snapshot(now: now) : stored
        return entry(configuration, snapshot: shown, now: now)
    }

    /// At midnight "19:40" becomes "yesterday 19:40"; the watch app reloads
    /// for everything else.
    fileprivate func timeline(_ configuration: WatchValueIntent) -> Timeline<MyValueEntry> {
        let snapshot = WatchSnapshotStore().read()
        let now = Date()
        let entries = [now, WatchValueDate.nextChange(after: now)].map { entry(configuration, snapshot: snapshot, now: $0) }
        return Timeline(entries: entries, policy: .atEnd)
    }

    private func entry(_ configuration: WatchValueIntent, snapshot: WatchSnapshot?, now: Date) -> MyValueEntry {
        MyValueEntry(
            date: now,
            glance: WatchValueGlance(snapshot: snapshot, choice: configuration.choice, look: configuration.look, now: now),
            link: WatchRoute.value(configuration.choice, tap: configuration.tap).url
        )
    }
}

/// The widget of a watch before watchOS 26, which cannot offer the settings:
/// the last reading, drawn and refreshed as before them.
struct MyValueStaticProvider: TimelineProvider {
    private let base = MyValueProvider()

    func placeholder(in context: Context) -> MyValueEntry {
        base.placeholder(in: context)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (MyValueEntry) -> Void) {
        completion(base.current(WatchValueIntent(), isPreview: context.isPreview))
    }

    func getTimeline(in _: Context, completion: @escaping @Sendable (Timeline<MyValueEntry>) -> Void) {
        completion(base.timeline(WatchValueIntent()))
    }
}

// MARK: - Widget

struct MyValueComplication: Widget {
    // One kind on every watch, so a placed widget also survives the update to
    // watchOS 26. Two types behind one `some`: only explicit returns allow it.
    // swiftformat:disable redundantReturn
    var body: some WidgetConfiguration {
        if #available(watchOS 26, *) {
            return AppIntentConfiguration(
                kind: WatchWidgetKind.latestMeasurement, intent: WatchValueIntent.self, provider: MyValueProvider()
            ) { entry in
                MyValueComplicationView(entry: entry)
            }
            .describedAsMyValue()
        } else {
            return StaticConfiguration(kind: WatchWidgetKind.latestMeasurement, provider: MyValueStaticProvider()) { entry in
                MyValueComplicationView(entry: entry)
            }
            .describedAsMyValue()
        }
    }

    // swiftformat:enable redundantReturn
}

private extension WidgetConfiguration {
    func describedAsMyValue() -> some WidgetConfiguration {
        configurationDisplayName(LocalizedStringResource("widget.latest_measurement.title"))
            .description(LocalizedStringResource("widget.metric.description"))
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct MyValueComplicationView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MyValueEntry

    private var form: WidgetReadingForm {
        switch family {
        case .accessoryInline: .inline
        case .accessoryCorner: .corner
        case .accessoryRectangular: .rectangular
        default: .circular
        }
    }

    var body: some View {
        WatchValueBlock(glance: entry.glance, form: form)
            .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchLatestMeasurement) }
            .widgetURL(entry.link)
    }
}
