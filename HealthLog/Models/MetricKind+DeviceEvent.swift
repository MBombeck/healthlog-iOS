import Foundation

public extension MetricKind {
    /// The server's name of this kind when it is a notification a device sent
    /// (the server's `EVENT_MEASUREMENT_TYPES`), else `nil`. Such a kind is an
    /// event on a day and never a numeric series: no line, no mean, no change.
    var deviceEventType: String? {
        switch self {
        case .irregularRhythmNotification, .highHeartRateEvent, .lowHeartRateEvent, .walkingSteadinessEvent,
             .breathingDisturbanceEvent, .hypertensionEvent, .lowCardioFitnessEvent:
            availabilitySummaryKey
        default:
            nil
        }
    }
}
