import Foundation
@testable import HealthLog

/// The logbook takes the server's name of an entry; the cases name a known one.
extension SideEffectsLogbookStore {
    @discardableResult
    func log(loggedAt: Date, kind: SideEffectKind, severity: Int, note: String?) async -> HLError? {
        await log(loggedAt: loggedAt, entry: kind.rawValue, severity: severity, note: note)
    }
}

extension GLP1LocalRepository {
    func addSideEffect(
        medicationID: String,
        loggedAt: Date,
        kind: SideEffectKind,
        severity: Int,
        note: String?
    ) async throws -> SideEffectEntrySnapshot {
        try await addSideEffect(medicationID: medicationID, loggedAt: loggedAt, entry: kind.rawValue, severity: severity, note: note)
    }
}
