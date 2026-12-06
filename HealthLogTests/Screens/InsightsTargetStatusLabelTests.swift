import Foundation
@testable import HealthLog
import Testing

/// The server emits a target's `classification.category`
/// as a canonical English token. The status chip shows it in the reader's
/// language through `targets.status.*`, like the web, and never a raw key.
@Suite("target classification chip in the reader's language")
struct InsightsTargetStatusLabelTests {
    /// The suite runs German; the 1.5 language run repeats it in Dutch.
    @Test("server tokens read in the interface language (German suite, Dutch language run)")
    func interfaceLanguageLabels() {
        let language = AppLanguage.current
        #expect(InsightsTargetStatusLabel.label(for: "Overweight")
            == language.pick(de: "Übergewicht", en: "Overweight", nl: "Overgewicht", ko: "과체중", es: "Sobrepeso", ru: "Избыточный вес"))
        #expect(InsightsTargetStatusLabel.label(for: "Hypertension Grade 1")
            == language.pick(
                de: "Hypertonie Grad 1", en: "Hypertension Grade 1", nl: "Hypertensie graad 1", ko: "고혈압 1기",
                es: "Hipertensión grado 1"
            ,
                ru: "Гипертония 1 степени"
            ))
        #expect(InsightsTargetStatusLabel.label(for: "Optimal")
            == language.pick(de: "Optimal", en: "Optimal", nl: "Optimaal", ko: "최적", es: "Óptima", ru: "Оптимально"))
    }

    @Test("an unknown token stays as the server sent it")
    func unknownTokenPassesThrough() {
        #expect(InsightsTargetStatusLabel.label(for: "Brand new category") == "Brand new category")
        #expect(InsightsTargetStatusLabel.label(for: "").isEmpty)
    }

    @Test("every token has text in every listed language, never its key", arguments: CatalogLanguages.listed)
    func everyTokenTranslated(language: String) {
        for (token, resource) in InsightsTargetStatusLabel.keys {
            let resolved = Bundle.main.localizedString(
                forKey: resource.key,
                value: nil,
                table: nil,
                localizations: [Locale.Language(identifier: language)]
            )
            #expect(resolved != resource.key && !resolved.isEmpty, "\(language): \(token)")
        }
    }

    @Test("Dutch reads Dutch")
    func dutchLabels() {
        let resolved = Bundle.main.localizedString(
            forKey: "targets.status.optimal",
            value: nil,
            table: nil,
            localizations: [Locale.Language(identifier: "nl")]
        )
        #expect(resolved == "Optimaal")
        #expect(InsightsTargetStatusLabel.keys.count == 42)
    }
}
