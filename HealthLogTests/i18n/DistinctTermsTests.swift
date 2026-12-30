import Foundation
@testable import HealthLog
import Testing

/// **Two things never share one word.**
///
/// In Russian a dose skipped on purpose and a forgotten one were both
/// "Пропущено", the period was "Период" (a span of time), and "fasting
/// glucose" had lost its "fasting", so a value after a meal was held against
/// the fasting range. Every value was translated and well formed, so no other
/// check saw it.
@Suite("Terms that must stay apart in every language")
struct DistinctTermsTests {
    private nonisolated static func value(_ key: String, _ language: String, in catalog: ParityCatalog.Root) throws -> String {
        let entry = try #require(catalog.strings[key], "\(key) is gone; follow it here")
        return try #require(ParityCatalog.value(entry, language: language), "\(key) \(language)").lowercased()
    }

    @Test("every state of a dose has a word of its own", arguments: ["HealthLog", "HealthLogWatch", "HealthLogWidgets"])
    func doseStates(target: String) throws {
        let catalog = try ParityCatalog.load(target: target)
        let keys = ["pending", "due", "overdue", "taken", "taken_late", "skipped", "missed"].map { "med.dose.state.\($0)" }
        for language in CatalogLanguages.listed {
            var seen: [String: String] = [:]
            for key in keys {
                let word = try Self.value(key, language, in: catalog)
                #expect(seen[word] == nil, "\(target) \(language): \(key) and \(seen[word] ?? "") both read \(word)")
                seen[word] = key
            }
        }
    }

    @Test("no other word for a missed dose reads like a skipped one")
    func missedIsNotSkipped() throws {
        let catalog = try ParityCatalog.load()
        for language in CatalogLanguages.listed {
            let skipped = try Self.value("med.dose.state.skipped", language, in: catalog)
            for key in ["med.verlauf.legend.missed", "med.heatmap.status.missed", "med.phases.missed"] {
                #expect(try Self.value(key, language, in: catalog) != skipped, "\(language): \(key)")
            }
        }
    }

    /// The filter shows the forgotten doses and the skipped ones; and with a
    /// missed dose in the list, the line under it says that none is open, not
    /// that none was missed.
    @Test("the filter for doses without a take is named after neither, nor is the line that nothing is open")
    func notTakenIsBoth() throws {
        let catalog = try ParityCatalog.load()
        for language in CatalogLanguages.listed {
            let filter = try Self.value("Not taken", language, in: catalog)
            for key in ["med.dose.state.skipped", "med.dose.state.missed"] {
                #expect(try Self.value(key, language, in: catalog) != filter, "\(language): \(key)")
            }
        }
        #expect(try !Self.value("med.detail.today.nothingOpen", "ru", in: catalog).contains("непринят"))
    }

    @Test("the menstrual period is not a time range, nor the cycle")
    func periodIsNotATimeRange() throws {
        let catalog = try ParityCatalog.load()
        let period = ["cycle.capture.period.header", "cycle.legend.period", "cycle.history.period", "seizures.trigger.MENSTRUATION"]
        for language in CatalogLanguages.listed {
            var others = ["Time range", "customMetric.detail.range.a11y", "sharing.unified.period.title", "Cycle"]
            // English says "period" for both.
            if language != "en" { others += ["Period", "timeline.period.label"] }
            let taken = try Set(others.map { try Self.value($0, language, in: catalog) })
            for key in period {
                let word = try Self.value(key, language, in: catalog)
                #expect(!taken.contains(word), "\(language): \(key) reads \(word)")
            }
        }
    }

    @Test("a fasting value says that it is one")
    func fastingSaysFasting() throws {
        let words = [
            "de": "nüchtern", "en": "fasting", "nl": "nuchter", "es": "en ayunas", "ko": "공복", "ru": "натощак", "zh-Hans": "空腹"
        ]
        let catalog = try ParityCatalog.load()
        for language in CatalogLanguages.listed {
            let word = try #require(words[language], "name the word for \"fasting\" in \(language)")
            for key in ["labs.catalog.fasting-glucose", "labs.catalog.fasting-insulin"] {
                #expect(try Self.value(key, language, in: catalog).contains(word), "\(language): \(key)")
            }
        }
    }

    /// A marker made from the catalogue finds its explanation in the language
    /// it was made in.
    @Test("every catalogue name leads to its own explanation")
    func seedNamesResolve() throws {
        let catalog = try ParityCatalog.load()
        for language in CatalogLanguages.listed {
            var names: [String: String] = [:]
            for seed in BiomarkerSeedCatalog.all where seed.hasExplainer {
                let entry = try #require(catalog.strings["labs.catalog.\(seed.slug)"])
                let name: String = try #require(ParityCatalog.value(entry, language: language))
                names[seed.slug] = name
            }
            let table = BiomarkerExplainer.seedNames { names[$0.slug] ?? $0.slug }
            for (slug, name) in names {
                #expect(BiomarkerExplainer.slug(ofMarkerNamed: name, seedNames: table) == slug, "\(language): \(name)")
            }
        }
    }

    /// Markers made up to 1.7.3 keep their name. The scan still takes a bare
    /// "Глюкоза" on paper for what it says.
    @Test("a marker with the old Russian name keeps its explanation")
    func oldRussianNames() {
        #expect(BiomarkerExplainer.slug(ofMarkerNamed: "Глюкоза") == "fasting-glucose")
        #expect(BiomarkerExplainer.slug(ofMarkerNamed: "Инсулин") == "fasting-insulin")
        #expect(BiomarkerExplainer.slug(ofMarkerNamed: "СРБ (С-реактивный белок)") == "hs-crp")
        #expect(BiomarkerExplainer.slug(forName: "Глюкоза") == nil)
        #expect(BiomarkerExplainer.catalogExplainer(forName: "Глюкоза") != nil)
    }
}
