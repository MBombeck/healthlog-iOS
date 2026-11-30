import Foundation
@testable import HealthLog
import Testing

/// M7 (BUGHUNT-1-SYNC) — the widget and intent extensions run the same open
/// ladder on the shared outbox while the app may hold it open or migrate it.
/// Only the app process may move a store aside.
@Suite("Store open failure — only the app moves a store aside (M7)")
struct StoreOpenFailureProcessTests {
    @Test("an extension never classifies a store corrupt, even one that is not a database")
    func extensionNeverMovesAside() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hl-store-process-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("outbox.sqlite")
        try Data("not a database".utf8).write(to: url)

        let corruption = NSError(domain: "NSSQLiteErrorDomain", code: 11)
        #expect(ModelContainerRecovery.classifyOpenFailure(corruption, storeURL: url, isAppProcess: false) == .transient)
        #expect(ModelContainerRecovery.classifyOpenFailure(corruption, storeURL: url, isAppProcess: true) == .corrupt)
    }
}
