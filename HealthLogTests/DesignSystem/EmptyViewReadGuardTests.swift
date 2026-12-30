import Foundation
import Testing

/// A read that hangs on a view which draws nothing until the read is in never
/// starts: SwiftUI gives `.task` and `.onAppear` to the children of a `Group`,
/// and an `if` that is false has none. The new Apple Health types, the server
/// diagnostics and the old update card all stood on the page and stayed away
/// for good. Such a read belongs to the screen (``NewHealthTypesRead``,
/// ``PushServerDiagnosticsRead``) or to a view that is always there.
@Suite("No read hangs on an empty view")
struct EmptyViewReadGuardTests {
    /// Known and not yet moved. The list may only get shorter.
    private static let known: Set<String> = [
        "HealthLog/DesignSystem/ReachabilityBanner.swift",
        "HealthLog/Screens/Insights/Sub/SameTimeBaselineBlock.swift",
        "HealthLog/Screens/Notifications/VorsorgeTrendStripView.swift"
    ]

    @Test("a Group that starts empty carries no task")
    func noTaskOnAnEmptyGroup() throws {
        var found: Set<String> = []
        let base = Self.root.appendingPathComponent("HealthLog")
        let walker = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
        for case let file as URL in walker where file.pathExtension == "swift" {
            let source = try String(contentsOf: file, encoding: .utf8)
            guard source.contains("Group {"), Self.hasReadOnEmptyGroup(source) else { continue }
            found.insert(file.path.replacingOccurrences(of: Self.root.path + "/", with: ""))
        }
        #expect(found.subtracting(Self.known).isEmpty, "a read that never starts")
        #expect(Self.known.subtracting(found).isEmpty, "fixed: take it off the list")
    }

    @Test("the scan tells the two shapes apart")
    func scan() {
        let empty = "    Group {\n        if let value {\n            Text(value)\n        }\n    }\n    .task { await load() }\n"
        let filled = "    Group {\n        if let value {\n            Text(value)\n        } else {\n            Loading()\n        }\n    }\n    .task {}\n"
        #expect(Self.hasReadOnEmptyGroup(empty))
        #expect(!Self.hasReadOnEmptyGroup(filled))
        #expect(!Self.hasReadOnEmptyGroup(empty.replacingOccurrences(of: ".task { await load() }", with: ".padding()")))
    }

    /// Whether a `Group` whose only content is one `if` without a last `else`
    /// is followed by `.task` or `.onAppear`. An `else if` on a state that
    /// holds at the start ("not settled yet") counts as filled: it is named
    /// with a leading `!`.
    private static func hasReadOnEmptyGroup(_ source: String) -> Bool {
        let lines = source.components(separatedBy: "\n")
        for (start, line) in lines.enumerated() where line.trimmingCharacters(in: .whitespaces) == "Group {" {
            let indent = String(line.prefix { $0 == " " })
            guard let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix(indent + "}") }) else { continue }
            let inner = indent + "    "
            let top = lines[(start + 1) ..< end].filter { text in
                text.hasPrefix(inner) && !text.hasPrefix(inner + " ") && !text.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }.map { $0.trimmingCharacters(in: .whitespaces) }
            guard top.first?.hasPrefix("if ") == true, !top.contains(where: { $0.hasPrefix("} else {") || $0.hasPrefix("} else if !") }),
                  // One `if` alone: a second statement may draw.
                  top.dropFirst().allSatisfy({ $0.hasPrefix("}") || $0.hasPrefix(")") }) else { continue }
            let modifiers = lines[(end + 1)...].prefix { text in
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                return trimmed.hasPrefix(".") || trimmed.hasPrefix("//") || text.hasPrefix(inner)
            }
            if modifiers.contains(where: { text in
                text.hasPrefix(indent + ".task") || text.hasPrefix(indent + ".onAppear") || text.hasPrefix(indent + ".hlFreshTask")
            }) { return true }
        }
        return false
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}
