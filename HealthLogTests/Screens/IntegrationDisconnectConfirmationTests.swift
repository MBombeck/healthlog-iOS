import Foundation
@testable import HealthLog
import Testing

/// **UI audit B3: "Disconnect" never acts on the first tap.**
///
/// Build 328 disconnected Withings, WHOOP, Nightscout and the server-OAuth
/// providers the moment the button was tapped. All of them now go through
/// `IntegrationDisconnectButton`, which asks first. This guard reads the
/// sources: a page that words its own disconnect button, or calls a store's
/// `disconnect()` outside the shared button, fails here.
@Suite("Integration disconnect asks first")
struct IntegrationDisconnectConfirmationTests {
    private nonisolated static func repoRoot(file: String = #filePath) -> URL {
        URL(fileURLWithPath: file)
            .deletingLastPathComponent() // Screens
            .deletingLastPathComponent() // HealthLogTests
            .deletingLastPathComponent() // <repo>
            .resolvingSymlinksInPath()
    }

    private nonisolated static let buttonFile = "IntegrationDisconnectButton.swift"

    /// Every `*.swift` under `HealthLog/Screens` and `HealthLog/Components`,
    /// without comment lines.
    private nonisolated static func viewSources() -> [(name: String, lines: [String])] {
        var out: [(String, [String])] = []
        for folder in ["HealthLog/Screens", "HealthLog/Components"] {
            let root = repoRoot().appendingPathComponent(folder)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in enumerator where url.pathExtension == "swift" {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let lines = text.components(separatedBy: "\n").map { line in
                    line.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : line
                }
                out.append((url.lastPathComponent, lines))
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    @Test("The sources are found (a moved test file must not pass empty)")
    func sourcesAreFound() {
        let names = Self.viewSources().map(\.name)
        #expect(names.contains(Self.buttonFile))
        for page in [
            "WithingsIntegrationScreen.swift",
            "WhoopIntegrationScreen.swift",
            "OAuthIntegrationScreen.swift",
            "NightscoutIntegrationScreen.swift"
        ] {
            #expect(names.contains(page), "\(page) not found")
        }
    }

    @Test("No page words its own disconnect button")
    func noHandMadeDisconnectButton() {
        for source in Self.viewSources() where source.name != Self.buttonFile {
            for (index, line) in source.lines.enumerated() where line.contains("HLButton(\"Disconnect\"") {
                Issue.record("\(source.name):\(index + 1) builds its own disconnect button; use IntegrationDisconnectButton")
            }
        }
    }

    @Test("A store's disconnect() is only called from the shared button's closure")
    func disconnectOnlyBehindTheQuestion() {
        var guarded = 0
        for source in Self.viewSources() where source.name != Self.buttonFile {
            for (index, line) in source.lines.enumerated() where line.contains(".disconnect()") {
                let before = index > 0 ? source.lines[index - 1] : ""
                if before.contains("IntegrationDisconnectButton(") {
                    guarded += 1
                } else {
                    Issue.record("\(source.name):\(index + 1) disconnects without IntegrationDisconnectButton")
                }
            }
        }
        // Withings, WHOOP, Nightscout, OAuth (connected) and OAuth (retired Fitbit).
        #expect(guarded == 5)
    }

    @Test("The shared button is the delete ladder's, with a confirmed step")
    @MainActor
    func sharedButtonAsksFirst() async throws {
        let source = try #require(Self.viewSources().first { $0.name == Self.buttonFile })
        let text = source.lines.joined(separator: "\n")
        // The ladder's button and nothing hand-made beside it.
        #expect(text.contains("HLDeleteButton("))
        #expect(!text.contains("HLButton("))
        #expect(!text.contains(".undoable"))

        let runs = RunCount()
        let action = IntegrationDisconnectButton.action(providerName: "Oura") { runs.total += 1 }
        #expect(action.requiresConfirmation, "the disconnect would run on the first tap")
        #expect(action.question != nil)
        // Building the step runs nothing; only the answered question does.
        #expect(runs.total == 0)
        await action.run()
        #expect(runs.total == 1)
    }

    @MainActor
    private final class RunCount {
        var total = 0
    }

    @Test("Question, message and answer exist in all five languages, in the web's German")
    func stringsAreComplete() throws {
        let url = Self.repoRoot().appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
        let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        func value(_ key: String, _ language: String) -> String? {
            let entry = strings[key] as? [String: Any]
            let localizations = entry?["localizations"] as? [String: Any]
            let unit = (localizations?[language] as? [String: Any])?["stringUnit"] as? [String: Any]
            return unit?["value"] as? String
        }
        let keys = [
            "integration.disconnect.confirm.title %@",
            "integration.disconnect.confirm.message",
            "integration.disconnect.confirm.action"
        ]
        for key in keys {
            for language in ["de", "en", "nl", "ko", "es"] {
                let text = value(key, language)
                #expect(text?.isEmpty == false, "\(key) has no \(language)")
            }
        }
        for language in ["de", "en", "nl", "ko", "es"] {
            #expect(value(keys[0], language)?.contains("%@") == true, "title lost the provider name in \(language)")
        }
        #expect(value(keys[0], "de") == "%@ trennen?")
        #expect(value(keys[1], "de") == "Künftige Synchronisierungen stoppen. Bereits importierte Werte bleiben in deinem Verlauf.")
        #expect(value(keys[2], "de") == "Trennen")
    }
}
