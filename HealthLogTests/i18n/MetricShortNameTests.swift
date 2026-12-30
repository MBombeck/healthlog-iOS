import Foundation
@testable import HealthLog
import Testing

/// #204, HealthLog#1553: the short forms of long metric names that the
/// server team and the app share. The glossary copy
/// (`scripts/l10n/web-glossary.json`, kept byte-equal to the web by
/// `scripts/l10n/check-web-glossary.py`) is the reference: every concept
/// `metric.<camelType>` with a `shortKey` has exactly one entry in
/// `MetricKindDescriptor.shortTitles`, under the web's key, with the web's
/// short form in every app language (the full name where a language has none).
/// The short form stands only in one-line slots; VoiceOver, running text and
/// the doctor report keep the full name.
@Suite("Metric short names follow the web glossary and stand only in one-line slots")
struct MetricShortNameTests {
    static let languages = ["de", "en", "nl", "es", "ko"]

    struct Concept {
        let id: String
        let shortKey: String
        /// language → ["name": …, "short": …]
        let terms: [String: [String: String]]
    }

    private nonisolated static func repoRoot(file: String = #filePath) -> URL {
        URL(fileURLWithPath: file)
            .deletingLastPathComponent() // i18n
            .deletingLastPathComponent() // HealthLogTests
            .deletingLastPathComponent() // <repo>
    }

    private nonisolated static func jsonObject(_ relativePath: String) throws -> [String: Any] {
        let data = try Data(contentsOf: repoRoot().appendingPathComponent(relativePath))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The glossary's metric concepts that carry a short-form key.
    private nonisolated static func metricConcepts() throws -> [Concept] {
        let glossary = try jsonObject("scripts/l10n/web-glossary.json")
        let concepts = try #require(glossary["concepts"] as? [[String: Any]])
        return concepts.compactMap { concept in
            guard let id = concept["id"] as? String, id.hasPrefix("metric."),
                  let shortKey = concept["shortKey"] as? String,
                  let terms = concept["terms"] as? [String: [String: String]] else { return nil }
            return Concept(id: id, shortKey: shortKey, terms: terms)
        }
    }

    /// `key → language → value` of the app catalog.
    private nonisolated static func catalogValues() throws -> [String: [String: String]] {
        let catalog = try jsonObject("HealthLog/Resources/Localizable.xcstrings")
        let strings = try #require(catalog["strings"] as? [String: Any])
        var values: [String: [String: String]] = [:]
        for (key, raw) in strings {
            let locs = ((raw as? [String: Any])?["localizations"] as? [String: Any]) ?? [:]
            for (language, block) in locs {
                let unit = (block as? [String: Any])?["stringUnit"] as? [String: Any]
                if let value = unit?["value"] as? String { values[key, default: [:]][language] = value }
            }
        }
        return values
    }

    private static var kindByShortKey: [String: MetricKind] {
        Dictionary(
            MetricKindDescriptor.shortTitles.map { ($0.value.key, $0.key) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    @Test("every glossary short form has its metric, and no metric has one the glossary lacks")
    func tableMatchesGlossary() throws {
        let concepts = try Self.metricConcepts()
        #expect(concepts.count >= 40, "the glossary copy has only \(concepts.count) short-form metrics")
        #expect(Set(Self.kindByShortKey.keys) == Set(concepts.map(\.shortKey)))
        // One key per kind: no two kinds share a short form.
        #expect(Self.kindByShortKey.count == MetricKindDescriptor.shortTitles.count)
        for (kind, short) in MetricKindDescriptor.shortTitles {
            #expect(short.key != kind.descriptor.title.key, "\(kind) points its short form at its title")
        }
    }

    @Test("the short form and the full name are the web's, word for word", arguments: languages)
    func wordForWord(language: String) throws {
        let values = try Self.catalogValues()
        var offenders: [String] = []
        for concept in try Self.metricConcepts() {
            guard let kind = Self.kindByShortKey[concept.shortKey],
                  let name = concept.terms[language]?["name"] else { continue }
            let titleKey = kind.descriptor.title.key
            let title = values[titleKey]?[language] ?? ""
            let short = values[concept.shortKey]?[language] ?? ""
            if title.compare(name, options: .caseInsensitive) != .orderedSame {
                offenders.append("\(titleKey): '\(title)' is not the shared name '\(name)'")
            }
            if let want = concept.terms[language]?["short"] {
                if short != want { offenders.append("\(concept.shortKey): '\(short)' is not '\(want)'") }
                if short.count >= title.count { offenders.append("\(concept.shortKey): '\(short)' is not shorter") }
            } else if short != title {
                offenders.append("\(concept.shortKey): without a short form it carries the name '\(title)', has '\(short)'")
            }
        }
        #expect(offenders.isEmpty, "\(language):\n\(offenders.joined(separator: "\n"))")
    }

    @Test("rejected proposals and metrics outside the glossary keep their title")
    func noShortFormWithoutAgreement() {
        for kind in [
            MetricKind.pulseWaveVelocity,
            .stairDescentSpeed,
            .walkingAsymmetry,
            .runningSpeed,
            .rowingSpeed,
            .weight,
            .sleep
        ] {
            #expect(MetricKindDescriptor.shortTitles[kind] == nil, "\(kind)")
            #expect(kind.descriptor.shortTitle.key == kind.descriptor.title.key, "\(kind)")
            #expect(kind.shortDisplayName == kind.displayName, "\(kind)")
        }
    }

    @Test("blood pressure, strain and stress keep their full name in every slot")
    func fullNameKept() {
        #expect(MetricKindDescriptor.keepsFullName == [.bloodPressure, .strainScore, .stressScore])
        for kind in MetricKindDescriptor.keepsFullName {
            #expect(MetricKindDescriptor.shortTitles[kind] != nil, "\(kind) needs no exception")
            #expect(kind.shortDisplayName == kind.displayName, "\(kind)")
        }
    }

    @Test("the tab strip pill shows the short form, the page title and VoiceOver the full name")
    func tabStripPill() {
        for kind in MetricKindDescriptor.shortTitles.keys {
            let selection = InsightsTabSelection.metric(kind)
            #expect(selection.pillTitle == kind.shortDisplayName, "\(kind)")
            // `title` is the pill's accessibility title and the page's name.
            #expect(selection.title == kind.displayName, "\(kind)")
        }
    }

    @Test("the HRV pill names the statistic its page shows, SDNN or RMSSD")
    func hrvPillNamesTheStatistic() {
        let hrv = InsightsTabSelection.metric(.hrv)
        #expect(hrv.naming(hrvShownAs: .hrv) == hrv)
        #expect(hrv.naming(hrvShownAs: .hrvRMSSD) == .metric(.hrvRMSSD))
        #expect(hrv.naming(hrvShownAs: .hrvRMSSD).pillTitle == MetricKind.hrvRMSSD.shortDisplayName)
        #expect(hrv.naming(hrvShownAs: .hrvRMSSD).title == MetricKind.hrvRMSSD.displayName)
        // Every other slot keeps its own name.
        #expect(InsightsTabSelection.metric(.weight).naming(hrvShownAs: .hrvRMSSD) == .metric(.weight))
        #expect(MetricKind.hrv.displayName != MetricKind.hrvRMSSD.displayName)
        let members: [InsightsTabSelection] = [hrv, .metric(.restingHeartRate)]
        let category = InsightsMetricCategory.allCases[0]
        // The category's pill keeps its own name; VoiceOver names the statistic.
        #expect(
            InsightsMetricTabStrip.categoryPillTitle(category, selection: hrv, members: members, hrvShownAs: .hrvRMSSD)
                == category.label
        )
        #expect(
            InsightsMetricTabStrip.categoryPillAccessibilityLabel(category, selection: hrv, members: members, hrvShownAs: .hrvRMSSD)
                .hasSuffix(MetricKind.hrvRMSSD.displayName)
        )
    }

    @Test("an Insights vitals tile shows the short form and speaks the full name")
    func vitalsTile() throws {
        let metric = DashboardMetric(
            id: "respiratoryRate", kind: .respiratoryRate, title: "Respiratory rate",
            latestValue: 15, secondaryValue: nil, unit: "", trend: .flat,
            sparkline: [15, 15], updatedAt: Date()
        )
        let tile = try #require(InsightsVitalsDashboard.tiles(from: [metric]).first)
        #expect(tile.shortTitle == MetricKind.respiratoryRate.shortDisplayName)
        #expect(tile.title == MetricKind.respiratoryRate.displayName)
        #expect(tile.accessibilityLabel.hasPrefix(MetricKind.respiratoryRate.displayName))
    }

    @Test("running text, the measurement table and the doctor report keep the full name")
    func fullNameElsewhere() throws {
        let values = try Self.catalogValues()
        for kind in MetricKindDescriptor.shortTitles.keys {
            let titleKey = kind.descriptor.title.key
            // Every report language whose table ships; one the code knows before
            // its catalog pass (`zh-Hans`) has no values to compare yet.
            for locale in ReportLocale.offered {
                let want = try #require(values[titleKey]?[locale.rawValue], "\(titleKey) \(locale)")
                #expect(DoctorReportStrings.metricName(kind, locale) == want, "\(kind) \(locale)")
            }
        }
    }

    @Test("es: State of mind is Estado emocional, Estado de ánimo stays the mood log")
    func spanishStateOfMind() throws {
        let values = try Self.catalogValues()
        #expect(values["State of mind"]?["es"] == "Estado emocional")
        #expect(values["health.permissions.type.stateOfMind"]?["es"] == "Estado emocional")
        for key in ["State of mind arrives from Apple Health", "insights.correlation.channel.STATE_OF_MIND_VALENCE"] {
            let value = try #require(values[key]?["es"])
            #expect(value.localizedCaseInsensitiveContains("estado emocional"), "\(key): \(value)")
            #expect(!value.localizedCaseInsensitiveContains("estado de ánimo"), "\(key): \(value)")
        }
        #expect(values["Mood"]?["es"] == "Estado de ánimo")
    }
}
