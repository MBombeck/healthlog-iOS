import Foundation
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

extension MedicationsRepository {
    /// A server since 1.49: it checks what an intake delete is about.
    static let checksDeletes: String = {
        let suite = "tests.medications.undo-precondition"
        MedicationCapabilities.record([.undoPrecondition], defaults: UserDefaults(suiteName: suite))
        return suite
    }()
}

extension SeenIntake {
    /// An entry the list named with its version.
    static let versionTwo = SeenIntake(takenAt: nil, skipped: false, syncVersion: 2)
}
