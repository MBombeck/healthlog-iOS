import Foundation

public extension MeasurementValue {
    /// Primary scalar component used for PATCH payloads. For BP returns
    /// systolic; the diastolic peer is updated server-side via the BP-pair
    /// linkage on `externalId`.
    var primaryComponent: Double {
        switch self {
        case let .scalar(v): v
        case let .bloodPressure(s, _): s
        }
    }
}
