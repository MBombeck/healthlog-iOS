import Foundation
import Testing

/// N11 — count texts that read "1 Werte", "Letzte 1 Termine" or "alle 1
/// heutigen Dosen" carry plural forms in de, en, nl and es: as the key's own
/// plural variation, or as a plural substitution for the counted argument.
@Suite("Count keys carry plural forms (N11)")
struct CountKeyPluralTests {
    static let appKeys = [
        "timeline.item.labDay %lld",
        "labs.merge.source %@ %lld %@",
        "labs.merge.moves %lld %lld",
        "labs.merge.done.moved %lld %lld",
        "labs.ocr.savedSkipped.%lld.%lld",
        "med.history.dueCount %lld",
        "You’ve taken all %lld of today’s doses.",
        "You’ve taken %lld of %lld doses today."
    ]
    static let widgetKeys = ["widget.compliance.doses %lld %lld"]

    @Test("App catalog count keys have a one and an other form", arguments: appKeys)
    func appKey(_ key: String) throws {
        try check(key, catalog: "HealthLog", languages: ["de", "en", "nl", "es"])
    }

    @Test("Widget catalog count keys have a one and an other form", arguments: widgetKeys)
    func widgetKey(_ key: String) throws {
        try check(key, catalog: "HealthLogWidgets", languages: ["de", "en", "nl"])
    }

    private func check(_ key: String, catalog: String, languages: [String], file: String = #filePath) throws {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent(catalog).appendingPathComponent("Resources/Localizable.xcstrings")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try #require(json["strings"] as? [String: Any])
        let entry = try #require(strings[key] as? [String: Any], "\(key) missing")
        let localizations = try #require(entry["localizations"] as? [String: Any])
        for lang in languages {
            let block = try #require(localizations[lang] as? [String: Any], "\(key)/\(lang) missing")
            var plurals: [[String: Any]] = []
            if let plural = (block["variations"] as? [String: Any])?["plural"] as? [String: Any] { plurals.append(plural) }
            for case let sub as [String: Any] in (block["substitutions"] as? [String: Any])?.values.map({ $0 }) ?? [] {
                if let plural = (sub["variations"] as? [String: Any])?["plural"] as? [String: Any] { plurals.append(plural) }
            }
            #expect(!plurals.isEmpty, "\(key)/\(lang): no plural forms")
            #expect(plurals.allSatisfy { $0["one"] != nil && $0["other"] != nil }, "\(key)/\(lang): one or other missing")
        }
    }
}
