import Foundation
@testable import HealthLog
import Testing

/// **What the ledger holds is read in one place.** While an undo is on its way
/// the ledger still has the take, and every place that read it directly set the
/// row back to taken. `MedicationsStore.ledgerDoses` leaves that take out.
@Suite("Guard: the dose ledger is read through ledgerDoses")
struct LedgerReadGuardTests {
    /// The direct reads that stay, by file with their number.
    private static let allowed = [
        "HealthLog/Stores/MedicationsStore+DoseConfirmation.swift": 1, // ledgerDoses itself
        // Whether a write may go out: until the undo has ended the take stands on the server.
        "HealthLog/Stores/MedicationsStore+LateSkip.swift": 1,
        "HealthLog/Stores/MedicationsStore+EditedDose.swift": 1,
        // Cold start, no store to ask: a banner before the app is up, Siri.
        "HealthLog/Services/NotificationService+ResolvedReminders.swift": 1,
        "HealthLog/Intents/MarkNextDoseTakenIntent.swift": 1
    ]

    /// Reads, and the ledger handed on under another name.
    private static func reads(in source: String) -> Int {
        source.matches(of: /[rR]esolvedDoseLedger(\(\))?\s*\.(read|entries)\(/).count
            + source.matches(of: /= *(\w+\??\.)*resolvedDoseLedger\b(?!\s*\.)/).count
    }

    @Test("no other place reads it, and none of the exceptions is outdated")
    func sources() throws {
        let root = Phase8SourceScan.repositoryRoot
        let walk = try #require(FileManager.default.enumerator(
            at: root.appendingPathComponent("HealthLog"),
            includingPropertiesForKeys: nil
        ))
        var found: [String: Int] = [:], seen = 0
        for case let url as URL in walk where url.pathExtension == "swift" {
            seen += 1
            let path = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            let count = try Self.reads(in: Phase8SourceScan.stripped(path))
            if count > 0 { found[path] = count }
        }
        #expect(seen > 400, "the scan must see the app")
        #expect(found == Self.allowed)
    }

    @Test("the guard sees each kind", arguments: [
        "resolvedDoseLedger.read().filter", "store?.resolvedDoseLedger.entries(recordedAfter: at)", "ResolvedDoseLedger().read()",
        "resolvedDoseLedger\n    .read()", "let ledger = medicationsStore.resolvedDoseLedger\n"
    ])
    func seesEach(source: String) {
        #expect(Self.reads(in: source) == 1)
        #expect(Self
            .reads(
                in: "resolvedDoseLedger.reopenings(); ledgerDoses; store.resolvedDoseLedger = ledger; let r = resolvedDoseLedger.reopenings()"
            ) ==
            0)
    }
}
