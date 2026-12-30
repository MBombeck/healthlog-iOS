import Foundation
import Testing

/// **The guard on intake deletes.** One place sends the DELETE of an intake,
/// and nothing there or on the way to it takes its condition from a row that
/// was only read (`MedicationsRepository+DeleteIntake.swift`). A new delete,
/// or a second way to the route, fails here first.
@Suite("Guard: every intake delete names what it is about")
struct UnconditionalIntakeDeleteGuardTests {
    private struct Line {
        let file: String
        let text: String
    }

    private static let home = "Repositories/MedicationsRepository+DeleteIntake.swift"

    private static func code() throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var files: [String: String] = [:]
        for target in ["HealthLog", "HealthLogWidgets", "HealthLogNotificationService", "HealthLogWatch"] {
            let folder = root.appendingPathComponent(target)
            guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walk where url.pathExtension == "swift" {
                let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
                files[url.path.replacingOccurrences(of: folder.path + "/", with: "")] = lines
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    .joined(separator: "\n")
            }
        }
        #expect(files.count > 100, "the scan must see the app")
        return files
    }

    /// Files whose text around a DELETE request names the intake route.
    private static func senders(in files: [String: String]) -> [String] {
        files.compactMap { file, text in
            let requests = text.matches(of: /method: \.delete/).contains { match in
                let end = text.index(match.range.upperBound, offsetBy: 240, limitedBy: text.endIndex) ?? text.endIndex
                return text[match.range.lowerBound ..< end].contains(/\/intake\//)
            }
            let shorthand = text.contains(/\.delete\(\s*"[^"]*\/intake\//)
            return requests || shorthand ? file : nil
        }.sorted()
    }

    @Test("one place sends it")
    func onePlace() throws {
        #expect(try Self.senders(in: Self.code()) == [Self.home])
    }

    @Test("a condition is built in the reviewed places only")
    func reviewedConditions() throws {
        let built = try Self.code().filter { $0.value.contains("IntakeUndoPrecondition(") }.keys.sorted()
        #expect(built == [
            Self.home,
            // The app's own mark: its key, its answer's version.
            "Repositories/MedicationsRepository+TakeBack.swift",
            // What an outbox row carries.
            "Repositories/OutboxQueue.swift"
        ])
    }

    @Test("no store or screen hands a delete the version or key of a row it read")
    func nothingFromTheList() throws {
        for (file, text) in try Self.code() where file.hasPrefix("Stores/") || file.hasPrefix("Screens/") {
            for call in text.matches(of: /(deleteIntake|undoOwnMark|\.undo)\([^)]*\)/) {
                #expect(!call.output.0.contains("syncVersion") && !call.output.0.contains("idempotencyKey"), "\(file): \(call.output.0)")
            }
        }
    }

    @Test("the guard sees a delete that names nothing")
    func seesOne() {
        let sample = """
        let req = APIRequest<EmptyResponse>(
            method: .delete,
            path: "/api/medications/\\(medicationId)/intake/\\(eventId)"
        )
        """
        #expect(Self.senders(in: ["New.swift": sample]) == ["New.swift"])
        #expect(Self.senders(in: ["New.swift": #"try await api.delete("/api/medications/m/intake/e")"#]) == ["New.swift"])
        #expect(Self.senders(in: ["Other.swift": #"method: .delete, path: "/api/medications/m""#]).isEmpty)
    }
}
