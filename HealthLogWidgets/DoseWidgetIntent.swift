import AppIntents
import WidgetKit

// The settings of the "Medications" widget (#368), the same on the iPhone
// and on the Watch. Compiled into both widget extensions; each brings the list
// of medications it knows (`DoseMedicationSource`).

/// One medication to choose, or all of them.
struct DoseMedicationEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.dose.medication.type")
    static let defaultQuery = DoseMedicationQuery()

    static let allID = "all"

    let id: String
    let title: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", image: .init(systemName: id == Self.allID ? "pills.fill" : "pills"))
    }

    static var all: DoseMedicationEntity {
        DoseMedicationEntity(id: allID, title: String(localized: "widget.dose.medication.all"))
    }
}

struct DoseMedicationQuery: EntityQuery {
    /// A medication that is gone, or away for a moment, stays chosen: the
    /// widget says so and never turns into another one.
    func entities(for identifiers: [String]) async throws -> [DoseMedicationEntity] {
        let known = DoseMedicationSource.medications()
        return identifiers.map { id in
            if id == DoseMedicationEntity.allID { return .all }
            let name = known.first { $0.id == id }?.name
            return DoseMedicationEntity(id: id, title: name ?? String(localized: "widget.dose.medication.gone"))
        }
    }

    func suggestedEntities() async throws -> [DoseMedicationEntity] {
        [.all] + DoseMedicationSource.medications().map { DoseMedicationEntity(id: $0.id, title: $0.name) }
    }

    func defaultResult() async -> DoseMedicationEntity? {
        .all
    }
}

enum DoseWidgetShowOption: String, AppEnum {
    case next
    case taken

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "widget.dose.show.type")
    static let caseDisplayRepresentations: [DoseWidgetShowOption: DisplayRepresentation] = [
        .next: DisplayRepresentation(title: "widget.dose.show.next"),
        .taken: DisplayRepresentation(title: "widget.dose.show.taken")
    ]
}

/// Every setting has the value the widget had before there were any, so one
/// placed earlier shows what it showed.
struct DoseWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "widget.dose.title"
    static let description = IntentDescription("widget.dose.description")

    @Parameter(title: "widget.dose.medication.parameter")
    var medication: DoseMedicationEntity?

    @Parameter(title: "widget.dose.show.parameter", default: .next)
    var show: DoseWidgetShowOption

    @Parameter(title: "widget.dose.direct.parameter", default: true)
    var takesDirectly: Bool

    /// There is nothing to tick off beside a count.
    static var parameterSummary: some ParameterSummary {
        When(\.$show, .equalTo, .next) {
            Summary {
                \.$medication
                \.$show
                \.$takesDirectly
            }
        } otherwise: {
            Summary {
                \.$medication
                \.$show
            }
        }
    }

    init() {}

    /// The one medication chosen, `nil` for all.
    var medicationID: String? {
        medication.flatMap { $0.id == DoseMedicationEntity.allID ? nil : $0.id }
    }
}
