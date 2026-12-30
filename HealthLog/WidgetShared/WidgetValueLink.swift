import Foundation

/// **Where a tap on "My value" leads on the iPhone** (#369): to the page of
/// the value, or straight into the form that records a new one. What the app
/// cannot record by hand opens its page instead of a wrong form.
enum WidgetValueLink {
    /// The kinds the app's form records by hand (`MeasureSheetView.supportedKinds`,
    /// a test keeps the two equal).
    static let loggableKinds: Set<MetricKind> = [
        .bloodPressure, .pulse, .restingHeartRate, .hrv, .respiratoryRate, .glucose, .spo2, .bodyTemperature, .painNRS,
        .weight, .bodyFat, .bodyWater, .boneMass, .waistCircumference, .gripStrength, .vo2Max
    ]

    /// - Parameters:
    ///   - choice: what the person picked, `nil` for the last reading.
    ///   - shown: the kind of the reading on display.
    static func url(choice: String?, shown kindRaw: String?, tap: WidgetValueTap) -> URL? {
        switch tap {
        case .log: logURL(choice) ?? viewURL(choice, shown: kindRaw)
        case .view: viewURL(choice, shown: kindRaw)
        }
    }

    private static func logURL(_ choice: String?) -> URL? {
        guard let choice else { return WidgetOverviewPlan.captureLink }
        if choice == WidgetValueChoice.mood { return URL(string: "healthlog://mood") }
        if let id = WidgetValueChoice.ownID(choice) { return ownURL(id, action: "log") }
        guard let kind = MetricKind(rawValue: choice), loggableKinds.contains(kind) else { return nil }
        return URL(string: "healthlog://capture/\(kind.rawValue)")
    }

    private static func viewURL(_ choice: String?, shown kindRaw: String?) -> URL? {
        if let id = choice.flatMap(WidgetValueChoice.ownID) { return ownURL(id, action: nil) }
        if choice == WidgetMetricSelection.stepsTodayToken {
            return InsightsLatestMeasurementDeepLink.url(forKindRaw: MetricKind.steps.rawValue)
        }
        return InsightsLatestMeasurementDeepLink.url(forKindRaw: kindRaw ?? choice)
    }

    private static func ownURL(_ id: String, action: String?) -> URL? {
        let path = [id, action].compactMap(\.self).joined(separator: "/")
        return URL(string: "healthlog://own-metric/\(path)")
    }
}
