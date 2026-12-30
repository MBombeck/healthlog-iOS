// Reads the built catalog of the app bundle; skip under the SPM test build.
#if !SWIFT_PACKAGE

    import Foundation
    @testable import HealthLog
    import Testing

    /// **A number and its noun, as the app shows them.** Splitting off "one" in
    /// Swift is enough for German and English; Russian says 2 дня and 5 дней,
    /// and its `one` is also 21 and 31. The catalog gate
    /// (`scripts/l10n/check-catalog-format.py`) finds a value without its
    /// forms; this suite reads a few of them through the calls the app uses.
    @Suite("Counted nouns take the right form")
    struct CountedNounPluralTests {
        private static func bundle(_ language: String) throws -> Bundle {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            return try #require(Bundle(path: path))
        }

        private static func suspected(_ count: Int, _ language: String) throws -> String {
            try String(
                localized: "seizures.summary.suspected \(count)",
                bundle: bundle(language),
                locale: Locale(identifier: language)
            )
        }

        @Test("one suspected seizure reads in the singular", arguments: [
            ("de", "1 Verdachtsfall ist aufgeführt, aber nicht mitgezählt."),
            ("en", "1 suspected seizure is listed but not counted."),
            ("nl", "1 vermoedelijke aanval staat in de lijst maar wordt niet meegeteld."),
            ("es", "1 crisis sospechosa aparece en la lista pero no se cuenta.")
        ])
        func oneSuspectedSeizure(language: String, sentence: String) throws {
            #expect(try Self.suspected(1, language) == sentence)
        }

        @Test("several keep the plural")
        func severalSuspectedSeizures() throws {
            #expect(try Self.suspected(2, "de") == "2 Verdachtsfälle sind aufgeführt, aber nicht mitgezählt.")
            #expect(try Self.suspected(2, "en") == "2 suspected seizures are listed but not counted.")
        }

        @Test("a Russian rhythm and an overdue check-up", arguments: [
            (2, "Каждые 2 недели", "Просрочено на 2 дня"),
            (5, "Каждые 5 недель", "Просрочено на 5 дней"),
            (21, "Каждую 21 неделю", "Просрочено на 21 день")
        ])
        func russianForms(count: Int, rhythm: String, overdue: String) throws {
            let russian = try Self.bundle("ru")
            let locale = Locale(identifier: "ru")
            let weeks = String(localized: "Every %d weeks", bundle: russian, locale: locale)
            let days = String(localized: "vorsorge.card.due.overdue", bundle: russian, locale: locale)
            #expect(String(format: weeks, locale: locale, count) == rhythm)
            #expect(String(format: days, locale: locale, count) == overdue)
        }

        @Test("deleting 21 measurements asks about 21, not about this one")
        func russianDeleteNamesTheCount() throws {
            let question = try String(
                localized: "Delete \(21) measurements?",
                bundle: Self.bundle("ru"),
                locale: Locale(identifier: "ru")
            )
            #expect(question == "Удалить 21 измерение?")
        }
    }

#endif
