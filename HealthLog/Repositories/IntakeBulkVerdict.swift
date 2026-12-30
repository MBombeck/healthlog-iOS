import Foundation

/// **Which `skipped` entry of `POST /api/medications/intake/bulk` is a no.**
///
/// Up to server 1.50 a lock, a timeout or a deadlock while one entry was
/// written came back as `200` with that entry `skipped` and the text of the
/// error as its reason. The app took every reason it did not know for a
/// refusal and dropped the dose. So only the reasons the server really refuses
/// with count (read in every release from 1.44.0 to 1.51.0); anything else,
/// and no reason at all, is a write that did not happen and goes out again.
/// Server 1.51.0 answers those with a `500` and names the rest `unwritable`.
enum IntakeBulkVerdict {
    /// The pinned instant is no dose of the plan.
    static let pinInvalidReason = "force_slot_invalid"

    static let finalReasons: Set<String> = [
        "medication_not_found",
        HLError.medicationIntakeNotTrackedReason,
        HLError.intakeKeyReusedReason,
        MedicationAlreadyTaken.pinOccupiedReason,
        pinInvalidReason,
        "injection_site_not_allowed",
        "unstable_external_id",
        "deleted_in_healthlog",
        MeasurementBatchAcceptance.Reason.unwritable
    ]

    /// The code of a dose the server did not write and gave no known reason
    /// for. Read as a server failure, so the dose stays queued.
    static let unexplainedCode = "medications.intake.unexplainedSkip"

    /// The error a skipped entry stands for.
    static func error(reason: String?) -> HLError {
        guard let reason, finalReasons.contains(reason) else {
            return .server(status: 503, code: unexplainedCode, message: reason ?? "skipped without a reason")
        }
        // v1.42: carry the code, so the surface and the outbox can name it.
        let code: String? = switch reason {
        case HLError.medicationIntakeNotTrackedReason: HLError.medicationIntakeNotTrackedCode
        case HLError.intakeKeyReusedReason: HLError.intakeKeyReusedCode
        default: nil
        }
        return .server(status: 422, code: code, message: reason)
    }

    static func isUnexplained(_ error: any Error) -> Bool {
        guard case let .server(_, code, _) = error as? HLError else { return false }
        return code == unexplainedCode
    }
}
