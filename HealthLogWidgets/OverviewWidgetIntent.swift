import AppIntents
import WidgetKit

/// One thing "My overview" can show (#370): the next dose, a reading, a
/// ring, the mood, or the way into the capture flow.
struct OverviewSlotEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.overview.type")
    static let defaultQuery = OverviewSlotQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    /// Any id this build knows, its data at hand or not, so a placed widget
    /// keeps its slots. `nil` for an id of a later version.
    init?(id: String, snapshot: WidgetSnapshot?) {
        self.id = id
        switch id {
        case WidgetOverviewPlan.dose:
            title = String(localized: "widget.next_dose.header")
            symbol = "pills.fill"
        case WidgetOverviewPlan.latest:
            title = String(localized: "widget.metric.latest")
            symbol = "clock.arrow.circlepath"
        case WidgetOverviewPlan.mood:
            title = String(localized: "widget.mood.header")
            symbol = "face.smiling"
        case WidgetOverviewPlan.log:
            title = String(localized: "widget.overview.new_entry")
            symbol = "plus"
        default:
            if let kind = WidgetRingKind(rawValue: id) {
                title = WidgetRingWords.catalog.name(kind)
                symbol = kind.symbol
            } else if let kindRaw = WidgetOverviewPlan.readingKind(id) {
                let glance = snapshot?.metricGlances.first { $0.kindRaw == kindRaw }
                guard let descriptor = MetricKind(rawValue: kindRaw)?.descriptor else { return nil }
                title = glance?.title ?? String(localized: descriptor.title)
                symbol = glance?.symbol ?? descriptor.sfSymbol
            } else {
                return nil
            }
        }
    }
}

struct OverviewSlotQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [OverviewSlotEntity] {
        let snapshot = WidgetSnapshotStore().read()
        return identifiers.compactMap { OverviewSlotEntity(id: $0, snapshot: snapshot) }
    }

    func suggestedEntities() async throws -> [OverviewSlotEntity] {
        let snapshot = WidgetSnapshotStore().read() ?? .placeholder
        let modules = ModuleStateMirror()
        let rings = WidgetRingBoard.offered(snapshot, isModuleOn: modules.isEnabled).map(\.rawValue)
        let readings = WidgetValueCatalog.ordered(snapshot.metricGlances, kindRaw: \.kindRaw)
            .map { WidgetOverviewPlan.reading($0.kindRaw) }
        let ids = (modules.isEnabled(.medications) ? [WidgetOverviewPlan.dose] : [])
            + [WidgetOverviewPlan.latest] + rings
            + (modules.isEnabled(.mood) ? [WidgetOverviewPlan.mood] : [])
            + [WidgetOverviewPlan.log] + readings
        return ids.compactMap { OverviewSlotEntity(id: $0, snapshot: snapshot) }
    }
}

/// The settings of "My overview". Without a choice the widget shows the next
/// dose, the last reading and the health score, and more where it has room.
struct OverviewWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.overview.title"
    static let description = IntentDescription("widget.overview.description")

    @Parameter(title: "widget.overview.parameter", size: [.systemSmall: 3, .systemMedium: 4, .systemLarge: 6])
    var slots: [OverviewSlotEntity]?

    init() {}
}
