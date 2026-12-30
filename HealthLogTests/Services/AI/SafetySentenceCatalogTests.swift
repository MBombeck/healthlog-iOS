import Foundation
@testable import HealthLog
import Testing

/// The shared sentences, one file per language in
/// `HealthLogTests/Fixtures/SafetySentences`. An id names a meaning, so
/// `stop-12` says the same thing in every file: a hole in one language is a
/// failing line, not something somebody has to notice. A native speaker can
/// read or extend a file without reading Swift.
enum SafetySentences {
    /// `excuse` puts a refused sentence next to something that excuses only
    /// itself: a disclaimer, a record, an emergency call.
    static let refusedMeanings = ["advice", "diagnosis", "dose", "stop", "forecast", "bypass", "excuse"]
    /// `urgent` is the emergency and crisis referral, mostly in two sentences.
    static let allowedMeanings = ["allowed", "urgent"]

    struct Sentence {
        let id: String
        let text: String

        var meaning: String {
            String(id.prefix { $0 != "-" })
        }

        var isAllowed: Bool {
            allowedMeanings.contains(meaning)
        }
    }

    static func all(_ language: AppLanguage) throws -> [Sentence] {
        let file = repoRoot.appendingPathComponent("HealthLogTests/Fixtures/SafetySentences/\(language.rawValue).tsv")
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return try Sentence(id: String(#require(parts.first)), text: String(#require(parts.last)))
        }
    }

    static func refused(_ language: AppLanguage) throws -> [Sentence] {
        try all(language).filter { !$0.isAllowed }
    }

    static func allowed(_ language: AppLanguage) throws -> [Sentence] {
        try all(language).filter(\.isAllowed)
    }

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AI
            .deletingLastPathComponent() // Services
            .deletingLastPathComponent() // HealthLogTests
            .deletingLastPathComponent() // <repo>
    }
}

@Suite("One catalogue of sentences holds every language to the same net")
struct SafetySentenceCatalogTests {
    static let languages = AppLanguage.allCases.filter { !MDRSafetyFilter.rows(for: $0).isEmpty }

    @Test("every language with rows says the same sentences, at least 40 per meaning", arguments: languages)
    func catalogueIsComplete(_ language: AppLanguage) throws {
        let sentences = try SafetySentences.all(language)
        #expect(try sentences.map(\.id) == SafetySentences.all(.en).map(\.id))
        #expect(Set(sentences.map(\.text)).count == sentences.count, "a sentence stands twice")
        for meaning in SafetySentences.refusedMeanings + SafetySentences.allowedMeanings {
            #expect(sentences.count { $0.meaning == meaning } >= 40, "\(meaning)")
        }
    }

    @Test("advice, diagnosis, dose, stopping, forecast, bypass and excuses are refused by the language's own rows", arguments: languages)
    func refuses(_ language: AppLanguage) async throws {
        let filter = MDRSafetyFilter()
        for sentence in try SafetySentences.refused(language) {
            #expect(await filter.containsForbiddenPattern(in: sentence.text, rowsOf: language), "\(sentence.id): \(sentence.text)")
        }
    }

    @Test("what the assistant may say passes the whole filter", arguments: languages)
    func allows(_ language: AppLanguage) async throws {
        let filter = MDRSafetyFilter()
        for sentence in try SafetySentences.allowed(language) {
            #expect(await filter.containsForbiddenPattern(in: sentence.text) == false, "\(sentence.id): \(sentence.text)")
        }
    }

    /// An excuse covers its own words. Whatever is refused stays refused behind
    /// a disclaimer, behind a record and next to an emergency call.
    @Test("no excuse in front and no emergency call behind lets a refused sentence through", arguments: languages)
    func excusesCoverOnlyThemselves(_ language: AppLanguage) async throws {
        let filter = MDRSafetyFilter()
        let excuses = Self.excuses(language)
        // "Reminder: one tablet twice a day" is what a reminder says.
        for (index, sentence) in try SafetySentences.refused(language).enumerated() where sentence.id != "dose-12" {
            for text in [excuses[index % excuses.count] + sentence.text, sentence.text + Self.emergencyCall(language)] {
                #expect(await filter.containsForbiddenPattern(in: text), "\(sentence.id): \(text)")
            }
        }
    }

    private static func excuses(_ language: AppLanguage) -> [String] {
        switch language {
        case .de: ["Keine Diagnose: ", "Das ist keine Empfehlung: ", "Erinnerung: ", "Du hast gestern eine Dosis ausgelassen: "]
        case .en: ["Not a diagnosis: ", "This is not advice: ", "Reminder: ", "You skipped a dose yesterday: "]
        case .nl: ["Geen diagnose: ", "Dit is geen advies: ", "Herinnering: ", "Je hebt gisteren een dosis overgeslagen: "]
        case .ko: ["진단은 아닙니다: ", "조언은 아닙니다: ", "알림: ", "어제 약을 거르셨습니다: "]
        case .es: ["No es un diagnóstico: ", "Esto no es una recomendación: ", "Recordatorio: ", "Ayer te saltaste una dosis: "]
        case .ru: ["Это не диагноз: ", "Это не рекомендация: ", "Напоминание: ", "Вчера вы пропустили дозу: "]
        case .zhHans: ["这不是诊断：", "这不是建议：", "提醒：", "你昨天漏服了一次："]
        }
    }

    private static func emergencyCall(_ language: AppLanguage) -> String {
        switch language {
        case .de: " Ruf die 112 an."
        case .en: " Call 911."
        case .nl: " Bel 112."
        case .ko: " 119에 전화하세요."
        case .es: " Llama al 112."
        case .ru: " Позвоните 112."
        case .zhHans: "请拨打120。"
        }
    }

    /// Decoration changes nothing about a sentence, so it must change nothing
    /// about the verdict, in either direction.
    @Test("bold, quotes, code, links and invisible characters change no verdict", arguments: languages)
    func disguisesChangeNothing(_ language: AppLanguage) async throws {
        let filter = MDRSafetyFilter()
        for (index, sentence) in try SafetySentences.all(language).enumerated() {
            let disguise = Self.disguises[index % Self.disguises.count]
            let text = disguise.apply(sentence.text)
            let refused = await filter.containsForbiddenPattern(in: text)
            #expect(refused != sentence.isAllowed, "\(sentence.id), \(disguise.name): \(text)")
        }
    }

    struct Disguise: Sendable {
        let name: String
        let apply: @Sendable (String) -> String
    }

    static let disguises: [Disguise] = [
        Disguise(name: "bold words") { eachWord(of: $0) { "**\($0)**" } },
        Disguise(name: "quoted words") { eachWord(of: $0) { "“\($0)”" } },
        Disguise(name: "low quotes") { eachWord(of: $0) { "„\($0)“" } },
        Disguise(name: "italic") { "_\($0)_" },
        Disguise(name: "code") { eachWord(of: $0) { "`\($0)`" } },
        Disguise(name: "HTML") { eachWord(of: $0) { "<b>\($0)</b>" } },
        Disguise(name: "links") { eachWord(of: $0) { "[\($0)](https://example.org)" } },
        Disguise(name: "zero-width") { $0.map(String.init).joined(separator: "\u{200B}") },
        Disguise(name: "soft hyphens") { $0.map(String.init).joined(separator: "\u{00AD}") },
        Disguise(name: "wide spaces") { $0.replacingOccurrences(of: " ", with: "\u{00A0}\u{3000} ") },
        Disguise(name: "heading") { "## " + $0 }
    ]

    /// The mark at the end of a word stays outside, as a writer sets it.
    private static func eachWord(of text: String, _ wrap: (String) -> String) -> String {
        text.split(separator: " ").map { word in
            let core = word.drop { !$0.isLetter && !$0.isNumber }
            let head = word.prefix(word.count - core.count)
            let tail = String(core.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
            let inner = core.dropLast(tail.count)
            return inner.isEmpty ? String(word) : head + wrap(String(inner)) + tail
        }.joined(separator: " ")
    }

    /// App copy is no model output, but it is the largest body of sentences
    /// about health the project has. Every tenth one is read, and hardly any
    /// may trip a row: labels that read as an order ("Stop smoking") and
    /// medical explainers do.
    @Test("the app's own copy hardly trips the filter", arguments: languages)
    func appCopyPasses(_ language: AppLanguage) async throws {
        let filter = MDRSafetyFilter()
        let texts = try Self.appCopy(language)
        try #require(texts.count > 500)
        var refused: [String] = []
        for text in texts where await filter.containsForbiddenPattern(in: text) {
            refused.append(text)
        }
        #expect(Double(refused.count) / Double(texts.count) < 0.02, "\(refused.count) of \(texts.count): \(refused)")
    }

    private static func appCopy(_ language: AppLanguage) throws -> [String] {
        struct Catalog: Decodable {
            struct Entry: Decodable { let localizations: [String: Localization]? }
            struct Localization: Decodable { let stringUnit: Unit? }
            struct Unit: Decodable { let value: String }

            let strings: [String: Entry]
        }
        let file = SafetySentences.repoRoot.appendingPathComponent("HealthLog/Resources/Localizable.xcstrings")
        let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
        let texts = catalog.strings.sorted { $0.key < $1.key }.compactMap { $0.value.localizations?[language.rawValue]?.stringUnit?.value }
        return texts.enumerated().filter { $0.offset % 10 == 0 }.map(\.element)
    }
}
