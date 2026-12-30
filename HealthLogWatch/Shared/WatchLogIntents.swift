import AppIntents

// Compiled into the watch app and its widget extension: the system asks for
// both when a control opens the app, and runs the intent in the app.

/// What the "Log" control leads to.
enum WatchLogChoice: String, AppEnum {
    case bloodPressure
    case weight
    case glucose
    case pulse
    case mood

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Log")

    static let caseDisplayRepresentations: [WatchLogChoice: DisplayRepresentation] = [
        .bloodPressure: DisplayRepresentation(title: "Blood pressure", image: .init(systemName: "waveform.path.ecg")),
        .weight: DisplayRepresentation(title: "Weight", image: .init(systemName: "scalemass")),
        .glucose: DisplayRepresentation(title: "Glucose", image: .init(systemName: "drop.fill")),
        .pulse: DisplayRepresentation(title: "Pulse", image: .init(systemName: "heart.fill")),
        .mood: DisplayRepresentation(title: "Mood", image: .init(systemName: "face.smiling"))
    ]

    /// The entry, or `nil` for the mood page.
    var kind: WatchMeasurementKind? {
        WatchMeasurementKind(rawValue: rawValue)
    }

    var route: WatchRoute {
        kind.map { .measure($0) } ?? .mood
    }

    var symbol: String {
        kind?.symbol ?? "face.smiling"
    }
}

/// Opens the watch app at one entry. It opens a page and stores nothing.
struct OpenWatchLogIntent: OpenIntent {
    static let title: LocalizedStringResource = "Log a value"
    static let description = IntentDescription("Opens the entry you choose. Nothing is saved until you confirm it.")

    @Parameter(title: "What do you want to log?", default: .bloodPressure)
    var target: WatchLogChoice

    init() {}

    init(target: WatchLogChoice) {
        self.target = target
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchNavigator.shared.open(target.route)
        return .result()
    }
}

/// Opens the watch app at today's medications. It never marks a dose.
struct OpenWatchMedicationsIntent: AppIntent {
    static let title: LocalizedStringResource = "Open medications"
    static let description = IntentDescription("Opens today's medications.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        WatchNavigator.shared.open(.medications)
        return .result()
    }
}
