import Foundation
import Testing

/// **One word per mood.** The widgets had the web's words, the watch a third
/// list: "Super gut" on the Home Screen, "Super" in the app. A target reads
/// its own catalog, so the words are copies, and this holds them together.
@Suite("Mood words: widgets and watch say what the app says")
struct MoodWordsTests {
    /// The keys of `MoodCopy.scoreLabel`, 1 to 5.
    private static let app = ["Awful", "Bad", "mood.score.ok", "Good", "Great"]

    private static func words(_ catalog: String, _ keys: [String]) throws -> [String: [String]] {
        let data = try Data(contentsOf: Phase8SourceScan.repositoryRoot.appendingPathComponent(catalog))
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(root["strings"] as? [String: Any])
        var result: [String: [String]] = [:]
        for key in keys {
            let entry = try #require(strings[key] as? [String: Any], "\(catalog): \(key)")
            for (language, value) in try #require(entry["localizations"] as? [String: [String: Any]]) {
                try result[language, default: []].append(#require((value["stringUnit"] as? [String: Any])?["value"] as? String))
            }
        }
        return result
    }

    @Test("the same five words in all seven languages")
    func sameWords() throws {
        let app = try Self.words("HealthLog/Resources/Localizable.xcstrings", Self.app)
        #expect(Set(app.keys) == ["de", "en", "nl", "ko", "es", "ru", "zh-Hans"])
        #expect(try Self.words("HealthLogWidgets/Resources/Localizable.xcstrings", (1 ... 5).map { "widget.mood.level.\($0)" }) == app)
        #expect(try Self.words("HealthLogWatchWidgets/Localizable.xcstrings", (1 ... 5).map { "watch.overview.mood.\($0)" }) == app)
        #expect(try Self.words("HealthLogWatch/Resources/Localizable.xcstrings", Self.app) == app)
    }

    @Test("the app and the watch app read those keys")
    func keys() throws {
        let copy = try Phase8SourceScan.stripped("HealthLog/Screens/Mood/MoodScreen.swift")
        let label = try #require(Phase8SourceScan.member(named: "static func scoreLabel(", in: copy))
        let watch = try Phase8SourceScan.stripped("HealthLogWatch/DesignSystem/WatchStyle.swift")
        for key in Self.app {
            #expect(label.contains("\"\(key)\""))
            #expect(watch.contains("title: \"\(key)\""))
        }
    }
}
