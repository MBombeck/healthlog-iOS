import Foundation

/// Why Apple Health readings are not getting through right now (#247),
/// as far as the last failed upload tells. "Sync everything now" says it when
/// it pauses. `nil` is a failure nobody can act on; the pause then stays
/// without a reason.
enum HealthUploadPauseReason: String, Sendable, Equatable {
    /// No answer in time, from a proxy (502, 504) or on the wire.
    case timeout
    /// Another upload of this account is still being worked on.
    case busy
    case offline
    /// The readings themselves were refused.
    case rejected

    init?(_ error: any Error) {
        if error is MeasurementBatchInvalid || error is MeasurementBatchAcceptanceError {
            self = .rejected
            return
        }
        switch error as? HLError {
        case .offline?, .network(.connectionLost)?, .network(.dnsFailure)?:
            self = .offline
        case .network(.timeout)?:
            self = .timeout
        case .rateLimited?, .idempotencyReplayInFlight?:
            self = .busy
        case let .server(status, _, _)?:
            switch status {
            case 502, 504: self = .timeout
            case 503: self = .busy
            case 400, 413, 422: self = .rejected
            default: return nil
            }
        default:
            return nil
        }
    }
}
