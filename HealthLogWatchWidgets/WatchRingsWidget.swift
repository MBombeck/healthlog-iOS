import AppIntents
import SwiftUI
import WidgetKit

// "My rings" on the Watch (#370), grown out of the health score ring and
// still placed under its identifier. Without a choice the round sizes show the
// health score as before; the rectangle starts with the rings of Home.

// MARK: - Settings

/// One ring to choose. A ring chosen before stays chosen while its data is
/// away, so a placed widget never loses its setting.
struct WatchRingEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Ring")
    static let defaultQuery = WatchRingQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    init(_ kind: WidgetRingKind) {
        id = kind.rawValue
        title = WatchWidgetWords().ringName(kind)
        symbol = kind.symbol
    }
}

struct WatchRingQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WatchRingEntity] {
        identifiers.compactMap(WidgetRingKind.init(rawValue:)).map(WatchRingEntity.init)
    }

    func suggestedEntities() async throws -> [WatchRingEntity] {
        WatchRingBoard.offered(WatchSnapshotStore().read() ?? .placeholder).map(WatchRingEntity.init)
    }
}

/// How two rings stand in the rectangle. Three always stand side by side:
/// nested they leave no room for their symbols.
enum WatchRingLook: String, AppEnum {
    case sideBySide
    case nested

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Look")
    static let caseDisplayRepresentations: [WatchRingLook: DisplayRepresentation] = [
        .sideBySide: DisplayRepresentation(title: "Side by side"),
        .nested: DisplayRepresentation(title: "Nested")
    ]

    var look: WidgetRingLook {
        self == .nested ? .nested : .sideBySide
    }
}

/// The settings of "My rings". All start empty: a health score ring placed
/// before they existed carries none and shows what it showed. Three single
/// choices instead of a list, which the small editor of the Watch shows as
/// three plain rows.
struct WatchRingsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "My rings"
    static let description = IntentDescription("Shows the values you choose as rings.")

    @Parameter(title: "First ring")
    var first: WatchRingEntity?

    @Parameter(title: "Second ring")
    var second: WatchRingEntity?

    @Parameter(title: "Third ring")
    var third: WatchRingEntity?

    @Parameter(title: "How should it look?")
    var look: WatchRingLook?

    /// Only the rectangle has room for more than one ring.
    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .accessoryRectangular) {
            Summary {
                \.$first
                \.$second
                \.$third
                \.$look
            }
        } otherwise: {
            Summary {
                \.$first
            }
        }
    }

    init() {}

    init(_ kinds: [WidgetRingKind]) {
        first = kinds.first.map(WatchRingEntity.init)
        second = kinds.dropFirst().first.map(WatchRingEntity.init)
        third = kinds.dropFirst(2).first.map(WatchRingEntity.init)
    }

    var chosen: [String] {
        [first, second, third].compactMap { $0?.id }
    }
}

// MARK: - Timeline

struct WatchRingsEntry: TimelineEntry {
    let kinds: [WidgetRingKind]
    var look: WidgetRingLook = .sideBySide
    let snapshot: WatchSnapshot
    let frame: WatchDoseFrame

    var date: Date {
        frame.date
    }
}

struct WatchRingsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> WatchRingsEntry {
        entry(for: WatchRingsIntent(), family: context.family, source: .sample(now: Date()), date: Date())
    }

    /// Empty from watchOS 26 on: the person sets the widget up on the wrist.
    /// watchOS 11 has no such editor and offers these as they are.
    func recommendations() -> [AppIntentRecommendation<WatchRingsIntent>] {
        if #available(watchOS 26.0, *) { return [] }
        let rings = WatchRingBoard.offered(WatchSnapshotStore().read() ?? .placeholder).filter { $0 != .cycle }
        return [AppIntentRecommendation(intent: WatchRingsIntent(), description: Text("My rings"))]
            + rings.map { AppIntentRecommendation(
                intent: WatchRingsIntent([$0]),
                description: Text(verbatim: WatchWidgetWords().ringName($0))
            ) }
    }

    func snapshot(for configuration: WatchRingsIntent, in context: Context) async -> WatchRingsEntry {
        entry(for: configuration, family: context.family, source: .current(isPreview: context.isPreview, now: Date()), date: Date())
    }

    func timeline(for configuration: WatchRingsIntent, in context: Context) async -> Timeline<WatchRingsEntry> {
        let now = Date()
        let source = WatchWidgetSource.current(isPreview: false, now: now)
        let shown = entry(for: configuration, family: context.family, source: source, date: now)
        // A number turns into yesterday's at midnight; the ring of the
        // medications changes with every dose besides.
        let dates = shown.kinds.contains(.medications) ? source.doseMoments(after: now) : [WatchValueDate.nextChange(after: now)]
        return Timeline(
            entries: [shown] + dates.map { entry(for: configuration, family: context.family, source: source, date: $0) },
            policy: .atEnd
        )
    }

    private func entry(
        for configuration: WatchRingsIntent,
        family: WidgetFamily,
        source: WatchWidgetSource,
        date: Date
    ) -> WatchRingsEntry {
        WatchRingsEntry(
            kinds: WatchRingBoard.kinds(
                chosen: configuration.chosen, isRectangle: family == .accessoryRectangular, snapshot: source.snapshot
            ),
            look: configuration.look?.look ?? .sideBySide,
            snapshot: source.snapshot,
            frame: source.frame(at: date)
        )
    }
}

// MARK: - Widget

struct WatchRingsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: WatchWidgetKind.healthScore, intent: WatchRingsIntent.self, provider: WatchRingsProvider()
        ) { entry in
            WatchRingsWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetBackdrop(surface: .watchHealthScore) }
                .widgetURL(entry.kinds.first?.link)
        }
        .configurationDisplayName(LocalizedStringResource("My rings"))
        .description(LocalizedStringResource("Shows the values you choose as rings."))
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct WatchRingsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WatchRingsEntry

    private var size: WatchRingsBlock.Size {
        switch family {
        case .accessoryInline: .inline
        case .accessoryCorner: .corner
        case .accessoryRectangular: .rectangular
        default: .circular
        }
    }

    var body: some View {
        WatchRingsBlock(kinds: entry.kinds, look: entry.look, snapshot: entry.snapshot, frame: entry.frame, size: size)
    }
}
