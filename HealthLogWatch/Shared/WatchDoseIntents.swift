import AppIntents
import Foundation

// The "Take" button of the dose widget and of the card (#320). Compiled into
// the app and the widget extension. The controls are in `WatchLogIntents.swift`.
//
// Only the app may talk to the iPhone, and only through the one way every tap
// in the app takes (`WatchConnectivityClient.markIntake`). So the button never
// sends anything itself: from watchOS 27 the system runs its intent in the app,
// before that the button opens the app on the choice for this dose.

/// What the app does when a button on the face asks. Set by the app at its
/// start; in the widget extension nobody is there, and the intent fails
/// instead of losing the tap without a word.
@MainActor
enum WatchFaceRequests {
    static var take: ((WatchFaceDose) async -> Void)?
    static var choose: ((WatchFaceDose) -> Void)?

    struct NotInApp: Error {}
}

/// The first tap on "Take": nothing is recorded, the button asks once more.
/// The system draws the tapped widget again by itself.
struct WatchArmDoseIntent: AppIntent {
    static let title: LocalizedStringResource = "med.dose.action.take"
    static let isDiscoverable = false

    @Parameter(title: "widget.dose.medication.type")
    var medicationID: String

    @Parameter(title: "widget.dose.show.next")
    var slot: Date

    init() {}

    init(_ dose: WatchFaceDose) {
        medicationID = dose.medicationID
        slot = dose.slot
    }

    func perform() async throws -> some IntentResult {
        try WatchTakeConfirmation.store(window: WatchTakeConfirmation.shownFor).arm(medicationId: medicationID, scheduledFor: slot)
        return .result()
    }
}

/// The second tap, watchOS 27: runs in the app without opening it.
struct WatchTakeDoseIntent: AppIntent {
    static let title: LocalizedStringResource = "med.dose.action.take"
    static let isDiscoverable = false

    @available(watchOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets {
        .main
    }

    @Parameter(title: "widget.dose.show.next")
    var doseID: String

    @Parameter(title: "widget.dose.medication.type")
    var medicationID: String

    @Parameter(title: "widget.dose.medication.type")
    var name: String

    @Parameter(title: "widget.dose.show.next")
    var slot: Date

    init() {}

    init(_ dose: WatchFaceDose) {
        doseID = dose.id
        medicationID = dose.medicationID
        name = dose.name
        slot = dose.slot
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let take = WatchFaceRequests.take else { throw WatchFaceRequests.NotInApp() }
        await take(WatchFaceDose(id: doseID, medicationID: medicationID, name: name, slot: slot))
        return .result()
    }
}

/// The button of the card, and every one before watchOS 27: opens the app on
/// the choice for this dose, where "Take" is the confirming tap.
struct WatchChooseDoseIntent: AppIntent {
    static let title: LocalizedStringResource = "med.dose.action.take"
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @Parameter(title: "widget.dose.show.next")
    var doseID: String

    @Parameter(title: "widget.dose.medication.type")
    var medicationID: String

    @Parameter(title: "widget.dose.medication.type")
    var name: String

    @Parameter(title: "widget.dose.show.next")
    var slot: Date

    init() {}

    init(_ dose: WatchFaceDose) {
        doseID = dose.id
        medicationID = dose.medicationID
        name = dose.name
        slot = dose.slot
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchFaceRequests.choose?(WatchFaceDose(id: doseID, medicationID: medicationID, name: name, slot: slot))
        return .result()
    }
}
