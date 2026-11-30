import Foundation

extension APIClient {
    /// The typed refusals of the routes whose `422` names each refused field
    /// under `details.issues[]`; every other answer falls through.
    ///
    /// - #191: the reminder-phase PUT names its bounds, so the sheet can say
    ///   the allowed range (``MedicationPhaseConfigRefusal``).
    /// - A profile write that saved nothing names each refused field, so the
    ///   form puts the reason under that field (``ProfileWriteRefusal``).
    static func throwIfIssuesRefusal(path: String, status: Int, body: Data) throws {
        if let refusal = MedicationPhaseConfigRefusal.from(path: path, status: status, body: body) {
            throw refusal
        }
        if let refusal = ProfileWriteRefusal.from(path: path, status: status, body: body) {
            throw refusal
        }
    }
}
