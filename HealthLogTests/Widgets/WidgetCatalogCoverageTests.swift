#if !SWIFT_PACKAGE

    import Foundation
    import Testing

    /// **Bughunt 5, H3 — every widget literal is in the widget's catalog.**
    ///
    /// The widget extension bundles only `HealthLogWidgets/Resources/
    /// Localizable.xcstrings`. A `String(localized: "Good")` that resolves in
    /// the app (whose catalog has the key) shows the raw English key in the
    /// widget, on every language. `check-missing-strings.sh` only sees dotted
    /// keys, so the mood widget's five level names slipped through. This scan
    /// covers every plain literal handed to `String(localized:)`, `Text(…)` and
    /// `LocalizedStringResource(…)` under `HealthLogWidgets/`.
    @Suite("Widget catalog covers every widget literal (H3)")
    struct WidgetCatalogCoverageTests {
        static let languages: Set<String> = ["de", "en", "nl", "ko", "es"]

        static func repoRoot() -> URL {
            URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // Widgets
                .deletingLastPathComponent() // HealthLogTests
                .deletingLastPathComponent() // repo
        }

        /// Key → languages that carry a value.
        static func catalog() throws -> [String: Set<String>] {
            let url = repoRoot().appendingPathComponent("HealthLogWidgets/Resources/Localizable.xcstrings")
            let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let strings = try #require(root["strings"] as? [String: Any])
            var out: [String: Set<String>] = [:]
            for (key, raw) in strings {
                let localizations = (raw as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
                out[key] = Set(localizations.compactMap { lang, value in
                    let unit = (value as? [String: Any])?["stringUnit"] as? [String: Any]
                    return (unit?["value"] as? String).map { _ in lang }
                })
            }
            return out
        }

        @Test("no widget literal is missing from the widget catalog in de, en, nl, ko, es")
        func everyLiteralLocalized() throws {
            let catalog = try Self.catalog()
            let pattern = try NSRegularExpression(
                pattern: #"(?:String\(localized:\s*|Text\(|LocalizedStringResource\()"((?:[^"\\]|\\.)*)""#
            )
            let root = Self.repoRoot().appendingPathComponent("HealthLogWidgets")
            let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
                .compactMap { $0 as? URL }
                .filter { $0.pathExtension == "swift" }
            #expect(!files.isEmpty)
            var missing: [String] = []
            for file in files {
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                for (index, line) in lines.enumerated() {
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                    let range = NSRange(line.startIndex..., in: line)
                    for match in pattern.matches(in: line, range: range) {
                        guard let keyRange = Range(match.range(at: 1), in: line) else { continue }
                        let key = String(line[keyRange])
                        if key.isEmpty || key.contains("\\(") { continue }
                        let have = catalog[key] ?? []
                        if !Self.languages.isSubset(of: have) {
                            missing.append("\(file.lastPathComponent):\(index + 1) \(key)")
                        }
                    }
                }
            }
            #expect(missing.isEmpty, "widget literals without a full widget-catalog entry: \(missing)")
        }

        /// **#378.** The extension carries no asset catalog either: a
        /// colour out of it draws nothing there. The trend line of the
        /// measurement widget was invisible that way, while the app target,
        /// where the pictures are taken, showed it.
        @Test("no widget view takes a colour from the app's asset catalog")
        func noAssetCatalogColours() throws {
            let pattern = try NSRegularExpression(pattern: #"\b(HLChartTints|HLChartGrid|HLColor|HLText|HLSurface|HLAccent)\."#)
            for folder in ["HealthLogWidgets", "HealthLog/WidgetShared"] {
                let root = Self.repoRoot().appendingPathComponent(folder)
                let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
                    .compactMap { $0 as? URL }
                    .filter { $0.pathExtension == "swift" }
                #expect(!files.isEmpty)
                for file in files {
                    let code = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                        .joined(separator: "\n")
                    let hits = pattern.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
                    #expect(hits == 0, "\(file.lastPathComponent) paints with an app-only colour")
                }
            }
        }

        /// **Bughunt 5, N8.** The Live Activity confirmed "Taken at 08:00"
        /// with the scheduled time for a tap at 10:37. The extension cannot be
        /// hosted here, so this pins the source: no confirmation formats a
        /// clock time, and nothing hands the scheduled instant to one.
        @Test("N8: the Live Activity confirmation names no scheduled time")
        func liveActivityConfirmationHasNoScheduledTime() throws {
            let url = Self.repoRoot().appendingPathComponent("HealthLogWidgets/MedicationLiveActivityWidget.swift")
            let source = try String(contentsOf: url, encoding: .utf8)
            #expect(!source.contains("takenAt: context.attributes.intakeScheduledFor"))
            #expect(!source.contains("LAStrings.takenAt("))
            #expect(source.contains("LAStrings.takenConfirmation"))
        }

        @Test("the five mood level names are the web's words in German")
        func moodLevelsGerman() throws {
            let url = Self.repoRoot().appendingPathComponent("HealthLogWidgets/Resources/Localizable.xcstrings")
            let root = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            let strings = try #require(root["strings"] as? [String: Any])
            func german(_ key: String) -> String? {
                let entry = strings[key] as? [String: Any]
                let de = (entry?["localizations"] as? [String: Any])?["de"] as? [String: Any]
                return (de?["stringUnit"] as? [String: Any])?["value"] as? String
            }
            #expect(german("widget.mood.level.1") == "Lausig")
            #expect(german("widget.mood.level.4") == "Gut")
            #expect(german("widget.mood.level.5") == "Super gut")
        }
    }

#endif
