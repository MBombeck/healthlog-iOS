import AppIntents
import WidgetKit

/// One ring to choose for "My rings" (#379). The list holds what the
/// snapshot knows; a ring chosen before stays chosen even while its data is
/// away, so a placed widget never loses its setting.
struct WidgetRingEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.rings.type")
    static let defaultQuery = WidgetRingQuery()

    let id: String
    let title: String
    let symbol: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbol))
    }

    init(_ kind: WidgetRingKind) {
        id = kind.rawValue
        title = WidgetRingWords.catalog.name(kind)
        symbol = kind.symbol
    }
}

struct WidgetRingQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetRingEntity] {
        identifiers.compactMap(WidgetRingKind.init(rawValue:)).map(WidgetRingEntity.init)
    }

    func suggestedEntities() async throws -> [WidgetRingEntity] {
        let modules = ModuleStateMirror()
        return WidgetRingBoard.offered(WidgetSnapshotStore().read() ?? .placeholder, isModuleOn: modules.isEnabled)
            .map(WidgetRingEntity.init)
    }
}

/// How the rings stand, as the edit sheet offers it.
enum WidgetRingLookOption: String, AppEnum {
    case sideBySide
    case nested
    case large

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.rings.look.type")
    static let caseDisplayRepresentations: [WidgetRingLookOption: DisplayRepresentation] = [
        .sideBySide: DisplayRepresentation(title: "widget.rings.look.side_by_side"),
        .nested: DisplayRepresentation(title: "widget.rings.look.nested"),
        .large: DisplayRepresentation(title: "widget.rings.look.large")
    ]

    var look: WidgetRingLook {
        switch self {
        case .sideBySide: .sideBySide
        case .nested: .nested
        case .large: .large
        }
    }
}

/// The settings of "My rings". Both start empty: a health score widget
/// placed before they existed carries neither and shows what it showed.
struct RingsWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.rings.title"
    static let description = IntentDescription("widget.rings.description")

    @Parameter(
        title: "widget.rings.parameter",
        size: [.systemSmall: 3, .systemMedium: 3, .systemLarge: 6, .accessoryCircular: 1, .accessoryRectangular: 3]
    )
    var rings: [WidgetRingEntity]?

    @Parameter(title: "widget.rings.look.parameter")
    var look: WidgetRingLookOption?

    init() {}
}

extension WidgetRingWords {
    /// The words out of the widget extension's own catalog.
    static var catalog: WidgetRingWords {
        WidgetRingWords(
            names: [
                .health: String(localized: "widget.ring.name.health"),
                .sleep: String(localized: "widget.ring.name.sleep"),
                .readiness: String(localized: "widget.ring.name.readiness"),
                .recovery: String(localized: "widget.ring.name.recovery"),
                .medications: String(localized: "widget.ring.name.medications"),
                .cycle: String(localized: "widget.ring.name.cycle"),
                .steps: String(localized: "widget.ring.name.steps")
            ],
            today: String(localized: "widget.compliance.today"),
            lastNight: String(localized: "widget.ring.last_night"),
            noValue: String(localized: "widget.ring.no_value"),
            noGoal: String(localized: "widget.ring.no_goal"),
            notToday: String(localized: "insights.derived.scoreRing.notToday"),
            ofGoal: { goal in String(localized: "widget.ring.of_goal \(goal)") },
            stepsSpoken: { total, goal in String(localized: "widget.ring.steps_spoken \(total) \(goal)") },
            ownSelection: String(localized: "widget.health_score.configured")
        )
    }
}
