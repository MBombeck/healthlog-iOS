import AppIntents
import Foundation
import SwiftUI
import WidgetKit

/// "What was my last blood pressure": reads the newest reading of one kind,
/// says value, unit and time, and hands the value to the next action of a
/// shortcut. Siri asks for Face ID or the passcode first, so a locked iPhone
/// says nothing.
struct GetLatestValueIntent: AppIntent {
    static let title: LocalizedStringResource = "intents.latestValue.title"

    static let description = IntentDescription("intents.latestValue.description")

    static let openAppWhenRun: Bool = false

    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Measurement")
    var kind: LatestValueKindAppEnum

    static var parameterSummary: some ParameterSummary {
        Summary("Get the latest value for \(\.$kind)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LatestValueEntity?> & ProvidesDialog & ShowsSnippetView {
        try await SystemBudget.run { try await performInBudget() }
    }

    /// The intent's work, in the system's time budget (``SystemBudget``).
    @MainActor
    private func performInBudget() async throws -> some IntentResult & ReturnsValue<LatestValueEntity?> & ProvidesDialog &
        ShowsSnippetView
    {
        let outcome = await LatestValue.run(
            kind: kind.domainKind,
            deps: IntentDependencies.resolve(),
            stored: LatestValue.storedGlances()
        )
        return .result(
            value: outcome.reading.map(LatestValueEntity.init),
            dialog: IntentDialog(outcome.resource),
            view: MeasurementIntentSnippet(glance: outcome.reading?.glance)
        )
    }
}

/// The same for one of the person's own metrics. An intent of its own,
/// because a shortcut parameter is either the fixed list or the person's.
struct GetLatestCustomValueIntent: AppIntent {
    static let title: LocalizedStringResource = "intents.latestCustomValue.title"

    static let description = IntentDescription("intents.latestCustomValue.description")

    static let openAppWhenRun: Bool = false

    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Custom metric")
    var metric: CustomMetricEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Get the latest value for \(\.$metric)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<LatestValueEntity?> & ProvidesDialog & ShowsSnippetView {
        try await SystemBudget.run { try await performInBudget() }
    }

    /// The intent's work, in the system's time budget (``SystemBudget``).
    @MainActor
    private func performInBudget() async throws -> some IntentResult & ReturnsValue<LatestValueEntity?> & ProvidesDialog &
        ShowsSnippetView
    {
        let outcome = await LatestValue.run(metric: metric, deps: IntentDependencies.resolve())
        return .result(
            value: outcome.reading.map(LatestValueEntity.init),
            dialog: IntentDialog(outcome.resource),
            view: MeasurementIntentSnippet(glance: outcome.reading?.glance)
        )
    }
}

/// What a shortcut gets: the number to calculate with, and beside it the
/// second blood pressure number, the unit and the time.
struct LatestValueEntity: TransientAppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Measurement")

    @Property(title: "Value")
    var value: Double

    @Property(title: "Diastolic")
    var diastolic: Double?

    @Property(title: "Unit")
    var unit: String

    @Property(title: "Date")
    var date: Date

    /// As the app shows it, "128/82" for blood pressure.
    private var shown = ""

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(unit.isEmpty ? shown : "\(shown) \(unit)")")
    }

    init() {
        value = 0
        unit = ""
        date = .distantPast
    }

    init(_ reading: LatestValue.Reading) {
        self.init()
        value = reading.value
        diastolic = reading.diastolic
        unit = reading.glance.unit
        date = reading.glance.recordedAt
        shown = reading.glance.formattedValue
    }
}

/// The kinds of ``MeasurableKindAppEnum`` and blood pressure, which the write
/// side keeps in an intent of its own because it takes two numbers.
enum LatestValueKindAppEnum: String, AppEnum, CaseIterable {
    case bloodPressure
    case weight
    case pulse
    case glucose
    case bodyTemperature
    case spo2
    case respiratoryRate
    case bodyFat

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Measurement")

    static let caseDisplayRepresentations: [LatestValueKindAppEnum: DisplayRepresentation] = [
        .bloodPressure: DisplayRepresentation(title: "Blood pressure"),
        .weight: DisplayRepresentation(title: "Weight"),
        .pulse: DisplayRepresentation(title: "Pulse"),
        .glucose: DisplayRepresentation(title: "Blood glucose"),
        .bodyTemperature: DisplayRepresentation(title: "Body temperature"),
        .spo2: DisplayRepresentation(title: "Blood oxygen"),
        .respiratoryRate: DisplayRepresentation(title: "Respiratory rate"),
        .bodyFat: DisplayRepresentation(title: "Body fat")
    ]

    var domainKind: MetricKind {
        MeasurableKindAppEnum(rawValue: rawValue)?.domainKind ?? .bloodPressure
    }
}

/// The small card under Siri's answer: the medium measurement widget as it
/// is, value and time on the left, the seven-day line on the right. Nothing
/// when there is no reading.
struct MeasurementIntentSnippet: View {
    let glance: WidgetSnapshot.MetricGlance?

    var body: some View {
        if let glance {
            LatestMeasurementWidgetView(
                entry: LatestMeasurementEntry(
                    date: .now,
                    resolved: .init(reading: glance.latest, trend: glance.trend, followsLatest: false),
                    pickedTitle: nil
                ),
                familyOverride: .systemMedium,
                tintOverride: .fullColor
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding()
        }
    }
}
