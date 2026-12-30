import AppIntents
import WidgetKit

/// One choosable metric of "My value". The list comes from the App Group
/// snapshot the app keeps current, so only metrics the person has data for are
/// offered, plus "Zuletzt erfasst", the choice the widget always had.
struct MeasurementMetricEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.metric.type")
    static let defaultQuery = MeasurementMetricQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    static var latest: MeasurementMetricEntity {
        MeasurementMetricEntity(
            id: WidgetMetricSelection.latestToken,
            title: String(localized: "widget.metric.latest"),
            symbol: WidgetValueChoice.latestSymbol
        )
    }

    /// The total of the day, not one of its samples (#378).
    static var stepsToday: MeasurementMetricEntity {
        MeasurementMetricEntity(
            id: WidgetMetricSelection.stepsTodayToken,
            title: String(localized: "widget.metric.steps_today"),
            symbol: WidgetRingKind.steps.symbol
        )
    }

    init(id: String, title: String, symbol: String) {
        self.id = id
        self.title = title
        self.symbol = symbol
    }

    /// **Any id resolves, its data at hand or not** (#369). An id left out
    /// here empties the setting, and the widget then shows the last reading of
    /// all under the name of the one that was picked.
    init(id: String, snapshot: WidgetSnapshot?) {
        let glances = (snapshot?.metricGlances ?? []) + (snapshot?.personalGlances ?? [])
        let glance = glances.first { $0.kindRaw == id }
        switch id {
        case WidgetMetricSelection.latestToken: self = .latest
        case WidgetMetricSelection.stepsTodayToken: self = .stepsToday
        case WidgetValueChoice.mood:
            self.init(id: id, title: String(localized: "widget.mood.header"), symbol: WidgetValueChoice.moodSymbol(4))
        case let own where WidgetValueChoice.isNamePrivate(own):
            self.init(
                id: id, title: glance?.title ?? String(localized: "widget.value.own_name"), symbol: WidgetValueChoice.ownSymbol
            )
        default:
            let descriptor = MetricKind(rawValue: id)?.descriptor
            self.init(
                id: id,
                title: glance?.title ?? descriptor.map { String(localized: $0.title) }
                    ?? String(localized: "widget.latest_measurement.header"),
                symbol: glance?.symbol ?? descriptor?.sfSymbol ?? WidgetValueChoice.emptySymbol
            )
        }
    }
}

struct MeasurementMetricQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MeasurementMetricEntity] {
        let snapshot = WidgetSnapshotStore().read()
        return identifiers.map { MeasurementMetricEntity(id: $0, snapshot: snapshot) }
    }

    /// "Last recorded" first, then the readings under their headings, in the
    /// order the Watch lists them in. Nothing of a module that is switched off.
    func suggestedEntities() async throws -> ItemCollection<MeasurementMetricEntity> {
        let snapshot = WidgetSnapshotStore().read()
        let modules = ModuleStateMirror()
        let ids = ((snapshot?.metricGlances ?? []) + (snapshot?.personalGlances ?? [])).map(\.kindRaw)
            .filter { !modules.isValueOff($0) }
        var groups = WidgetValueChoice.grouped(ids) { $0 }
        if snapshot?.steps != nil {
            if groups.first?.group == .body {
                groups[0].items.append(WidgetMetricSelection.stepsTodayToken)
            } else {
                groups.insert((.body, [WidgetMetricSelection.stepsTodayToken]), at: 0)
            }
        }
        return ItemCollection(sections: [ItemSection(items: [.init(MeasurementMetricEntity.latest)])] + groups.map { group in
            ItemSection(group.group.title, items: group.items.map { .init(MeasurementMetricEntity(id: $0, snapshot: snapshot)) })
        })
    }

    func defaultResult() async -> MeasurementMetricEntity? {
        .latest
    }
}

/// The settings of "My value". None is required: no metric means "Zuletzt
/// erfasst", so a widget placed before a setting existed carries no value for
/// it and keeps showing and opening what it did.
struct MeasurementWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.latest_measurement.title"
    static let description = IntentDescription("widget.metric.description")

    @Parameter(title: "widget.metric.parameter")
    var metric: MeasurementMetricEntity?

    @Parameter(title: "widget.value.look", default: .automatic)
    var look: WidgetValueLook

    @Parameter(title: "widget.value.tap", default: .view)
    var tap: WidgetValueTap

    init() {}

    init(metric: MeasurementMetricEntity?) {
        self.metric = metric
    }

    /// The kind to resolve, `nil` for "Zuletzt erfasst".
    var choice: String? {
        guard let id = metric?.id, id != WidgetMetricSelection.latestToken else { return nil }
        return id
    }
}

extension ModuleStateMirror {
    /// Whether the module behind a choice of "My value" is switched off.
    func isValueOff(_ choice: String) -> Bool {
        WidgetValueChoice.module(of: choice).flatMap(ModuleKey.from(wireKey:)).map(isOff) ?? false
    }
}
