import Foundation
import Testing

/// Build-8 coherence guard — enforces the checked-in parity glossary
/// (`HealthLogTests/Resources/ParityGlossary.json`) against the German catalog.
///
/// The glossary is the reviewed record of HealthLog's canonical German
/// terminology (Compliance→Therapietreue, Start→Dashboard, Arztbericht→
/// Gesundheitsbericht, …). This guard iterates every German `stringUnit` value
/// and fails when a **forbidden legacy term** appears — with per-term key
/// exceptions (e.g. `documents.kind.doctorReport` legitimately keeps
/// "Arztbericht" as the inbound document type). It reads the glossary JSON so
/// the convention can evolve without touching test code.
///
/// Only deterministic, catalog-wide sweeps are hard-enforced (see the JSON's
/// `forbiddenTerms`). Partial / per-hit drifts (Rekorde, Ovulation) live in the
/// advisory `canonicalTerms` record and are not scanned, to avoid false
/// positives on legitimately-retained wording.
@Suite("Glossary-Guard — verbotene Alt-Termini nicht in DE-Werten (mit Ausnahmen)")
struct GlossaryGuardTests {
    // MARK: - Glossary model

    struct Glossary: Decodable {
        let forbiddenTerms: [ForbiddenTerm]
        let canonicalTerms: [CanonicalTerm]
    }

    struct ForbiddenTerm: Decodable {
        let term: String
        let caseSensitive: Bool
        let canonical: String
        let exceptKeys: [String]
        let rationale: String
    }

    struct CanonicalTerm: Decodable {
        let forbidden: String
        let canonical: String
        let note: String
    }

    // MARK: - Loading

    private nonisolated static func loadGlossary(file: String = #filePath) throws -> Glossary {
        // <repo>/HealthLogTests/i18n/GlossaryGuardTests.swift
        //   → <repo>/HealthLogTests/Resources/ParityGlossary.json
        let glossaryURL = URL(fileURLWithPath: file)
            .deletingLastPathComponent() // → HealthLogTests/i18n
            .deletingLastPathComponent() // → HealthLogTests
            .appendingPathComponent("Resources")
            .appendingPathComponent("ParityGlossary.json")
        let data = try Data(contentsOf: glossaryURL)
        return try JSONDecoder().decode(Glossary.self, from: data)
    }

    private nonisolated static func contains(_ haystack: String, _ needle: String, caseSensitive: Bool) -> Bool {
        caseSensitive
            ? haystack.contains(needle)
            : haystack.range(of: needle, options: .caseInsensitive) != nil
    }

    // MARK: - Tests

    @Test("Glossary-Fixture ist wohlgeformt (forbiddenTerms + canonicalTerms vorhanden)")
    func glossaryFixtureLoads() throws {
        let glossary = try Self.loadGlossary()
        #expect(!glossary.forbiddenTerms.isEmpty, "forbiddenTerms leer — Fixture kaputt?")
        #expect(!glossary.canonicalTerms.isEmpty, "canonicalTerms leer — Fixture kaputt?")
        // The two headline conventions the plan names explicitly must be present.
        let canonicalForbidden = Set(glossary.canonicalTerms.map(\.forbidden))
        #expect(canonicalForbidden.contains("Compliance"))
        #expect(canonicalForbidden.contains("Start (Tab)"))
    }

    @Test("Kein verbotener Alt-Terminus in deutschen Katalog-Werten (Ausnahme-Keys respektiert)")
    func noForbiddenTermsInGermanValues() throws {
        let glossary = try Self.loadGlossary()
        let catalog = try ParityCatalog.load()
        var offenders: [String] = []
        for term in glossary.forbiddenTerms {
            let exceptions = Set(term.exceptKeys)
            for (key, entry) in catalog.strings where !exceptions.contains(key) {
                guard let value = ParityCatalog.value(entry, language: "de") else { continue }
                if Self.contains(value, term.term, caseSensitive: term.caseSensitive) {
                    offenders.append("'\(term.term)'→'\(term.canonical)' in \(key) :: \(value.prefix(64))")
                }
            }
        }
        #expect(
            offenders.isEmpty,
            "Verbotene Alt-Termini in DE-Werten (\(offenders.count)): \(offenders.sorted().prefix(20))"
        )
    }

    @Test("Ausnahme-Keys existieren wirklich im Katalog (Ausnahmeliste nicht verrottet)")
    func exceptionKeysStillExist() throws {
        let glossary = try Self.loadGlossary()
        let catalog = try ParityCatalog.load()
        var stale: [String] = []
        for term in glossary.forbiddenTerms {
            for key in term.exceptKeys where catalog.strings[key] == nil {
                stale.append("\(term.term): \(key)")
            }
        }
        #expect(stale.isEmpty, "Ausnahme-Keys zeigen auf entfernte Katalog-Keys: \(stale)")
    }

    // MARK: - Web glossary (server team, healthlog-ios-#202)

    /// Repository root, anchored at this file.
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

    /// Every `stringUnit` value of one localization block, plural variants and
    /// substitutions included, with its path inside the block.
    private nonisolated static func leafValues(_ block: [String: Any], path: String = "") -> [(String, String)] {
        var found: [(String, String)] = []
        if let unit = block["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
            found.append((path, value))
        }
        for (axis, cases) in (block["variations"] as? [String: Any]) ?? [:] {
            for (name, sub) in (cases as? [String: Any]) ?? [:] {
                if let sub = sub as? [String: Any] {
                    found += leafValues(sub, path: "\(path)/\(axis).\(name)")
                }
            }
        }
        for (name, sub) in (block["substitutions"] as? [String: Any]) ?? [:] {
            if let sub = sub as? [String: Any] {
                found += leafValues(sub, path: "\(path)/%\(name)")
            }
        }
        return found
    }

    /// One retired synonym of the web glossary, compiled.
    private struct RetiredTerm {
        let language: String
        let regex: NSRegularExpression
        let text: String
        /// Key prefix the entry is limited to (`keys` on the web).
        let keys: String?
    }

    /// A retired term matches at the start of a word (so inflections match),
    /// `wholeWord` pins the end too: the web guard's rule, verbatim.
    private nonisolated static func retiredTerm(_ raw: Any, language: String) throws -> RetiredTerm {
        let spec = (raw as? [String: Any]) ?? ["text": raw as? String ?? ""]
        let text = try #require(spec["text"] as? String)
        let body = NSRegularExpression.escapedPattern(for: text).replacingOccurrences(of: " ", with: "\\s+")
        let tail = (spec["wholeWord"] as? Bool) == true ? "(?![\\p{L}\\p{N}])" : ""
        let options: NSRegularExpression.Options = (spec["caseSensitive"] as? Bool) == true ? [] : [.caseInsensitive]
        let regex = try NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])" + body + tail, options: options)
        return RetiredTerm(language: language, regex: regex, text: text, keys: spec["keys"] as? String)
    }

    /// Every retired synonym and spelling of the glossary in the app's languages.
    private nonisolated static func retiredTerms(_ context: WebGlossaryContext) throws -> [RetiredTerm] {
        var terms: [RetiredTerm] = []
        for concept in (context.glossary["concepts"] as? [[String: Any]]) ?? [] {
            let forbidden = (concept["forbidden"] as? [String: [Any]]) ?? [:]
            for language in context.languages {
                terms += try (forbidden[language] ?? []).map { try retiredTerm($0, language: language) }
            }
        }
        for (language, spelling) in (context.glossary["spelling"] as? [String: [String: Any]]) ?? [:]
            where context.languages.contains(language)
        {
            terms += try ((spelling["forbidden"] as? [Any]) ?? []).map { try retiredTerm($0, language: language) }
        }
        return terms
    }

    /// `locale|key|text` for each allow entry.
    private nonisolated static func allowIds(_ entries: [[String: Any]]) -> [String] {
        entries.compactMap { entry in
            guard let locale = entry["locale"] as? String, let key = entry["key"] as? String,
                  let text = entry["text"] as? String else { return nil }
            return "\(locale)|\(key)|\(text)"
        }
    }

    private struct WebGlossaryContext {
        let glossary: [String: Any]
        let rules: [String: Any]
        let languages: [String]
        let catalogs: [(String, [String: Any])]
    }

    private nonisolated static func loadWebGlossary() throws -> WebGlossaryContext {
        let glossary = try jsonObject("scripts/l10n/web-glossary.json")
        let parity = try jsonObject("HealthLogTests/Resources/ParityGlossary.json")
        let rules = try #require(parity["webGlossary"] as? [String: Any])
        let languagesFile = try jsonObject("scripts/l10n/languages.json")
        let appLanguages = try #require(languagesFile["languages"] as? [String: Any]).keys
        let webLocales = try #require(glossary["locales"] as? [String])
        let languages = webLocales.filter { appLanguages.contains($0) }
        var catalogs: [(String, [String: Any])] = []
        for path in try #require(rules["catalogs"] as? [String]) {
            try catalogs.append((path, jsonObject(path)))
        }
        return WebGlossaryContext(glossary: glossary, rules: rules, languages: languages, catalogs: catalogs)
    }

    @Test("Web-Glossar: Kopie geladen, Sprachen der App abgedeckt")
    func webGlossaryCopyLoads() throws {
        let context = try Self.loadWebGlossary()
        let concepts = try #require(context.glossary["concepts"] as? [[String: Any]])
        #expect(concepts.count >= 50, "web-glossary.json hat nur \(concepts.count) Konzepte")
        #expect(Set(context.languages) == ["de", "en", "nl", "es", "ko", "ru"], "Sprachen: \(context.languages)")
    }

    @Test("Web-Glossar: kein abgelöstes Synonym in den App-Katalogen (Ausnahmen mit Grund)")
    func noRetiredWebSynonyms() throws {
        let context = try Self.loadWebGlossary()
        let terms = try Self.retiredTerms(context)
        let skipPrefixes = ((context.rules["skipKeyPrefixes"] as? [[String: Any]]) ?? []).compactMap { $0["prefix"] as? String }
        let appAllow = Self.allowIds((context.rules["allow"] as? [[String: Any]]) ?? [])
        let allowed = Set(Self.allowIds((context.glossary["allow"] as? [[String: Any]]) ?? []) + appAllow)
        var used: Set<String> = []
        var offenders: [String] = []
        for (path, catalog) in context.catalogs {
            for (key, rawEntry) in (catalog["strings"] as? [String: Any]) ?? [:] {
                let locs = ((rawEntry as? [String: Any])?["localizations"] as? [String: Any]) ?? [:]
                for language in context.languages {
                    guard let block = locs[language] as? [String: Any] else { continue }
                    for (leaf, value) in Self.leafValues(block) {
                        let range = NSRange(value.startIndex..., in: value)
                        for term in terms where term.language == language && key.hasPrefix(term.keys ?? "") {
                            guard term.regex.firstMatch(in: value, range: range) != nil else { continue }
                            // A skipped prefix or an allowed value counts as used.
                            let exemption = skipPrefixes.first(where: key.hasPrefix)
                                ?? ["\(language)|\(key)|\(term.text)"].first(where: allowed.contains)
                            if let exemption {
                                used.insert(exemption)
                            } else {
                                offenders.append("\(path) \(key)\(leaf) [\(language)] '\(term.text)': \(value.prefix(64))")
                            }
                        }
                    }
                }
            }
        }
        #expect(offenders.isEmpty, "Abgelöste Begriffe (\(offenders.count)): \(offenders.sorted().prefix(20))")
        // An exception that matches nothing any more has outlived its cause.
        let stale = (appAllow + skipPrefixes).filter { !used.contains($0) }
        #expect(stale.isEmpty, "Verwaiste Ausnahmen: \(stale)")
    }

    @Test("Web-Glossar: jeder Anker-Key trägt seinen Begriff")
    func anchorsCarryTheirTerm() throws {
        let context = try Self.loadWebGlossary()
        let concepts = try #require(context.glossary["concepts"] as? [[String: Any]])
        let byId = Dictionary(uniqueKeysWithValues: concepts.compactMap { concept -> (String, [String: Any])? in
            guard let id = concept["id"] as? String else { return nil }
            return (id, concept)
        })
        var anchors: [[String: Any]] = []
        for concept in concepts {
            for anchor in (concept["anchors"] as? [[String: Any]]) ?? [] {
                anchors.append(anchor.merging(["concept": concept["id"] ?? ""]) { current, _ in current })
            }
        }
        let appAnchors = (context.rules["anchors"] as? [[String: Any]]) ?? []
        anchors += appAnchors
        var found: Set<String> = []
        var offenders: [String] = []
        for anchor in anchors {
            guard let key = anchor["key"] as? String, let conceptId = anchor["concept"] as? String,
                  let form = anchor["form"] as? String, let match = anchor["match"] as? String,
                  let concept = byId[conceptId],
                  let terms = concept["terms"] as? [String: [String: Any]] else { continue }
            for (path, catalog) in context.catalogs {
                guard let entry = (catalog["strings"] as? [String: Any])?[key] as? [String: Any] else { continue }
                found.insert(key)
                let locs = (entry["localizations"] as? [String: Any]) ?? [:]
                let source = catalog["sourceLanguage"] as? String
                for language in context.languages {
                    // A language without a short form carries the full name, as on the web.
                    let fallback = form == "short" ? terms[language]?["name"] as? String : nil
                    // The app shows no en dash; a glossary range ("Pain (0–10)")
                    // reads "Pain (0-10)" in the app, the server's decision (#204).
                    guard let want = ((terms[language]?[form] as? String) ?? fallback)?
                        .replacingOccurrences(of: "\u{2013}", with: "-") else { continue }
                    let unit = (locs[language] as? [String: Any])?["stringUnit"] as? [String: Any]
                    guard let have = (unit?["value"] as? String) ?? (language == source ? key : nil) else { continue }
                    let ok = match == "exact"
                        ? have.compare(want, options: .caseInsensitive) == .orderedSame
                        : have.range(of: want, options: .caseInsensitive) != nil
                    if !ok { offenders.append("\(path) \(key) [\(language)] '\(have)' statt '\(want)'") }
                }
            }
        }
        #expect(offenders.isEmpty, "Anker ohne Glossar-Begriff (\(offenders.count)): \(offenders.sorted().prefix(20))")
        let missing = appAnchors.compactMap { $0["key"] as? String }.filter { !found.contains($0) }
        #expect(missing.isEmpty, "App-Anker ohne Katalog-Key: \(missing)")
    }
}
