import Foundation
@testable import HealthLog
import Testing

/// What a widget, an extension or a Live Activity knows about an account goes
/// when the account does.
@Suite("Shared files at sign-out")
struct AppGroupFileTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("app-group-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test("every file about the account is gone, the others stay")
    func removal() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for file in AppGroupFile.allCases {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(file.name))
        }
        AppContainer.removeAccountFiles(containerURL: folder)
        let left = try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(left == Set(AppGroupFile.allCases.filter { $0.ending != .removedAtSignOut }.map(\.name)))
    }

    /// The mood tapped by one person on the phone of the next one.
    @Test("a mood tapped in the widget does not reach the next account")
    func moodOfTheAccountBefore() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = WidgetMoodOutcomeStore(url: folder.appendingPathComponent(WidgetMoodOutcomeStore.filename))
        let tapped = Date.now.addingTimeInterval(-600)
        store.record(score: 2, kind: .recorded, now: tapped)
        // What a widget reads after sign-out: the placeholder, dated never.
        let before = store.applied(to: nil, snapshotGeneratedAt: .distantPast)
        #expect(before.recentMood?.score == 2, "over an empty snapshot the tap wins")
        AppContainer.removeAccountFiles(containerURL: folder)
        #expect(store.applied(to: nil, snapshotGeneratedAt: .distantPast).recentMood == nil)
    }

    @Test("every file name in the shared code is a case")
    func everyFileIsListed() throws {
        let root = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let known = Set(AppGroupFile.allCases.map(\.name))
        var found: Set<String> = []
        for part in [
            "HealthLog/WidgetShared",
            "HealthLog/PushRelay",
            "HealthLog/LiveActivity",
            "HealthLogWidgets",
            "NotificationServiceExtension"
        ] {
            let files = FileManager.default.enumerator(at: root.appending(path: part), includingPropertiesForKeys: nil)
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift" else { continue }
                let source = try String(contentsOf: file, encoding: .utf8)
                for match in source.matches(of: /static let \w*[fF]ilename(?:: String)? = "([^"]+)"/) {
                    found.insert(String(match.1))
                }
            }
        }
        #expect(!found.isEmpty)
        #expect(found.subtracting(known) == [], "say what becomes of it at sign-out")
    }

    /// The widgets repaint inside the snapshot reset.
    @Test("the files go before the widgets repaint")
    func removedBeforeRepaint() throws {
        let source = try String(
            contentsOf: URL(filePath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "HealthLog/Stores/AppContainer+Logout.swift"),
            encoding: .utf8
        )
        let removal = try #require(source.range(of: "Self.removeAccountFiles()"))
        let repaint = try #require(source.range(of: "widgetSnapshotWriter.reset()"))
        #expect(removal.lowerBound < repaint.lowerBound)
    }
}
