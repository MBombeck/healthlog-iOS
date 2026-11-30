import Foundation
@testable import HealthLog
import Testing

// swiftlint:disable force_unwrapping

/// M4 (BUGHUNT-1-SYNC) — the dose import reads by date from its ledger on.
/// A dose entered in Health afterwards with a time before that start was read
/// by no sweep. The anchored change query that already reports deletions also
/// reports it as added; the import now takes it from there.
@Suite("Dose import: backdated doses arrive (M4)", .serialized, .mockURLSession)
struct LateDoseImportTests {
    /// A reader whose date read sees only `dated`, and whose change query
    /// reports `late` as added after a first, anchor-only page.
    final class LateDoseReader: AppleHealthMedicationReading, AppleHealthDoseDeletionReading, @unchecked Sendable {
        let dated: [AppleHealthDoseRecord]
        let late: [AppleHealthDoseRecord]
        private let lock = NSLock()
        private var pages = 0

        init(dated: [AppleHealthDoseRecord], late: [AppleHealthDoseRecord]) {
            self.dated = dated
            self.late = late
        }

        var isAvailable: Bool {
            true
        }

        func requestAuthorization() async throws {}

        func readMedications() async throws -> [AppleHealthMedicationRecord] {
            [AppleHealthMedicationRecord(conceptIdentifier: "concept-A", name: "Med")]
        }

        func readDoseEvents(since start: Date?) async throws -> [AppleHealthDoseRecord] {
            dated.filter { start == nil || $0.recordedAt >= start! }
        }

        func readDoseDeletions(after anchor: Data?) async throws -> AppleHealthDoseDeletionPage {
            let page = lock.withLock { () -> Int in
                pages += 1
                return pages
            }
            guard anchor != nil else { return AppleHealthDoseDeletionPage(deletedIDs: [], anchor: Data("A\(page)".utf8)) }
            return AppleHealthDoseDeletionPage(deletedIDs: [], anchor: Data("A\(page)".utf8), addedDoses: late)
        }
    }

    @Test("M4: a dose entered in Health with a time ten days back is imported on the next sweep")
    func backdatedDoseArrivesThroughTheChangeQuery() async throws {
        let (api, kc) = MedFixtures.makeAPI()
        let recorder = MedicationRequestRecorder()
        DoseImportServerBoundsTests.serve(recorder, refusing: [])
        let now = Date()
        let today = DoseImportServerBoundsTests.dose("TODAY", takenAt: now.addingTimeInterval(-3600))
        let backdated = DoseImportServerBoundsTests.dose("TEN-DAYS-BACK", takenAt: now.addingTimeInterval(-10 * 24 * 3600))
        let reader = LateDoseReader(dated: [today], late: [backdated])
        let fixture = try MedFixtures.makeImporter(api: api, keychain: kc, reader: reader)

        _ = await fixture.importer.sync() // first pass: today's dose, the change anchor is set
        _ = await fixture.importer.sync() // the change query now reports the backdated dose

        #expect(DoseImportServerBoundsTests.postedIDs(recorder).flatMap(\.self).contains("TEN-DAYS-BACK"))
        #expect(fixture.ledger.pendingIdentities().isEmpty)
    }
}

// swiftlint:enable force_unwrapping
