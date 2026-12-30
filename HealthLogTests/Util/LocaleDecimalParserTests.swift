import Foundation
@testable import HealthLog
import Testing

/// Locale-aware decimal parsing for typed numeric input. Locks the
/// behaviours the naive `Double(text.replacing(",","."))` idiom got wrong:
/// German comma decimals, grouped thousands, and explicit parse failure.
@Suite("LocaleDecimalParser (A360-5 H-4)")
struct LocaleDecimalParserTests {
    private let de = Locale(identifier: "de_DE")
    private let en = Locale(identifier: "en_US")

    @Test("German comma decimal parses")
    func germanComma() {
        #expect(LocaleDecimalParser.parse("5,5", locale: de) == 5.5)
        #expect(LocaleDecimalParser.parse("72,4", locale: de) == 72.4)
    }

    @Test("German grouped thousands parse (the naive replace broke this)")
    func germanGrouped() {
        // "1.234,5" is 1234.5 in de-DE. The old replace turned it into the
        // unparseable "1.234.5" → nil; the formatter reads it correctly.
        #expect(LocaleDecimalParser.parse("1.234,5", locale: de) == 1234.5)
    }

    @Test("English dot decimal parses on both locales")
    func englishDot() {
        #expect(LocaleDecimalParser.parse("72.4", locale: en) == 72.4)
        // A de-locale user who typed a dot still succeeds via the fallback.
        #expect(LocaleDecimalParser.parse("72.4", locale: de) == 72.4)
    }

    @Test("empty / whitespace / garbage returns nil (visible failure, not silent zero)")
    func failures() {
        #expect(LocaleDecimalParser.parse("", locale: de) == nil)
        #expect(LocaleDecimalParser.parse("   ", locale: de) == nil)
        #expect(LocaleDecimalParser.parse("abc", locale: de) == nil)
        // Multi-dot ambiguous input must not silently read as 1.0.
        #expect(LocaleDecimalParser.parse("1.000.000", locale: en) == nil)
    }

    @Test(
        "a mark behind a zero is the decimal mark in every locale",
        arguments: ["de_DE", "en_DE", "es_ES", "it_IT", "nl_NL", "pt_BR", "en_US", "zh_Hans_CN", "de_CH", "fr_FR"]
    )
    func leadingZero(identifier: String) {
        let locale = Locale(identifier: identifier)
        let readings: [(String, Double)] = [
            ("0.125", 0.125), ("0,125", 0.125), ("0.014", 0.014), ("0,004", 0.004),
            ("-0.125", -0.125), ("−0,125", -0.125), (".125", 0.125), ("00.125", 0.125), ("0,5", 0.5)
        ]
        for (typed, value) in readings {
            #expect(LocaleDecimalParser.parse(typed, locale: locale) == value, "\(typed) in \(identifier)")
        }
        #expect(LocaleDecimalParser.parse("0.125.000", locale: locale) == nil)
    }

    @Test("a group behind a real digit still groups")
    func groupingStays() {
        #expect(LocaleDecimalParser.parse("1.000", locale: de) == 1000)
        #expect(LocaleDecimalParser.parse("10.500", locale: de) == 10500)
        #expect(LocaleDecimalParser.parse("1,000", locale: en) == 1000)
    }

    @Test("plain integer parses")
    func integer() {
        #expect(LocaleDecimalParser.parse("80", locale: de) == 80)
        #expect(LocaleDecimalParser.parse("80", locale: en) == 80)
    }
}
