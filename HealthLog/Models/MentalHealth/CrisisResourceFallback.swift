import Foundation

// DEFENSIVE client-bundled crisis-resource fallback for the PHQ-9 item-9
// safety path.
//
// On a positive item-9 the server returns the locale-resolved `crisis` set in the
// POST response — that is the authoritative source and is rendered when present.
// But a positive item-9 must NEVER go unsignposted, so the client ALSO bundles
// every set of the server's `src/lib/mental-health/crisis-resources.ts`
// (verbatim, server `release/v1.51.0`, #1989 and #1990) and resolves one when:
//
//   - the upload fails / is offline (no 201 → no server `crisis`), OR
//   - the server fails the request or omits `crisis` despite `item9Flagged`
//     (deploy skew / older server), OR
//   - a flagged history row is re-opened (history never carries the set).
//
// ``forLocale(_:)`` is a line-for-line copy of `crisisResourcesForLocale`:
// the region subtag decides first, whatever the language, then the bare
// country code, then the language. The store sends and resolves
// ``AppLanguage/regionTag`` (`de-AT`, `nl-BE`, `en-US`, `ko-KR`), so the
// fallback lands on the same set the server would have sent: 142 in Austria,
// 1813 in Belgium, 988 in the US, 109 in South Korea, 3114 in France, 12356
// in mainland China, Portugal's lines for an English interface in Portugal
// (never the Brazilian lines alone). The NAMES
// are CLIENT i18n (`mentalHealth.crisisResource.<id>.name`, from the server's
// `messages/*.json`); only the contact lines + emergency numbers are literal
// here.
//
// ⚠️ MAINTENANCE: these phone numbers / URLs are a clinical-safety surface. They
// duplicate server-owned data and must be kept in lockstep with
// `crisis-resources.ts` (`CrisisResourceFallbackLockstepTests` pins v1.51.0).
// Stale numbers are a hazard.
public enum CrisisResourceFallback {
    /// International fallback (default, incl. plain "en") — emergency 112.
    static let international = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"]),
            CrisisResource(id: "euEmotionalSupport", contacts: ["116 123"])
        ]
    )

    /// Germany ("de*") — TelefonSeelsorge + youth lines. Emergency 112.
    static let germany = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(
                id: "telefonSeelsorge",
                contacts: ["0800 111 0 111", "0800 111 0 222", "telefonseelsorge.de"]
            ),
            CrisisResource(id: "nummerGegenKummer", contacts: ["116 111"]),
            CrisisResource(id: "krisenchat", contacts: ["krisenchat.de"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Austria ("de-at" / "de_at" / "at") — Telefonseelsorge Österreich (142).
    /// Emergency 112.
    static let austria = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "telefonSeelsorgeAt", contacts: ["142", "telefonseelsorge.at"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Switzerland ("de-ch" / "de_ch" / "ch") — Die Dargebotene Hand (143).
    /// Emergency 112.
    static let switzerland = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "dargeboteneHand", contacts: ["143", "143.ch"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// **Parity 1.6b — the combined DE/AT/CH set the server serves for a BARE
    /// "de".** `User.locale` is a short code, so a de-AT or de-CH user is
    /// indistinguishable from a de-DE one; serving the German freephone numbers
    /// alone left an Austrian or Swiss user in crisis looking at numbers that do
    /// not connect from their country. Leads with 112 (valid in all three), then
    /// each country's own line, with the worldwide directory exactly once at the
    /// end — byte-for-byte the composition of `DE_AT_CH` in the server's
    /// `crisis-resources.ts`. The two AT/CH resource NAMES exist in
    /// `Localizable.xcstrings` since 3cea342f, so raising the offline fallback
    /// to this set can no longer render raw keys.
    static let germanSpeaking = CrisisResourceSet(
        emergencyNumber: "112",
        resources: germany.resources.filter { $0.id != "findahelpline" }
            + austria.resources.filter { $0.id != "findahelpline" }
            + switzerland.resources.filter { $0.id != "findahelpline" }
            + [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
    )

    /// United States ("en-us" / "en_us*" / "us") — 988 + Crisis Text Line.
    /// Emergency 911.
    static let unitedStates = CrisisResourceSet(
        emergencyNumber: "911",
        resources: [
            CrisisResource(id: "lifeline988", contacts: ["988"]),
            CrisisResource(id: "crisisTextLine", contacts: ["Text HOME to 741741"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Brazil, reached only by the bare region code "br" — CVV by phone and
    /// chat, SAMU (192) as the emergency number.
    static let brazil = CrisisResourceSet(
        emergencyNumber: "192",
        resources: [
            CrisisResource(id: "cvv", contacts: ["188", "cvv.org.br/chat"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Portugal ("pt-PT" / "pt_PT") — SNS 24 (option 4) and SOS Voz Amiga.
    /// Emergency 112.
    static let portugal = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "sns24", contacts: ["808 24 24 24"]),
            CrisisResource(id: "sosVozAmiga", contacts: ["213 544 545", "sosvozamiga.org"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Portuguese with no region signal ("pt", "pt-BR", "pt-AO", …): 112 and
    /// the worldwide directory first, then Brazil's and Portugal's own lines,
    /// each named with its country (server `PT_BR_AMBIGUOUS`).
    static let portugueseSpeaking = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
            + brazil.resources.filter { $0.id != "findahelpline" }
            + [CrisisResource(id: "samu", contacts: ["192"])]
            + portugal.resources.filter { $0.id != "findahelpline" }
    )

    /// The Netherlands ("nl-NL" / "nl_NL") — 113 Zelfmoordpreventie. Emergency 112.
    static let netherlands = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "zelfmoordpreventie113", contacts: ["113", "0800-0113", "113.nl"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Belgium ("nl-BE" / "nl_BE" / "be") — Zelfmoordlijn 1813. Emergency 112.
    static let belgium = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "zelfmoordlijn1813", contacts: ["1813", "zelfmoord1813.be"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// South Korea (region "kr", and Korean without a region) — the national
    /// suicide prevention line 109. Emergency 119.
    static let southKorea = CrisisResourceSet(
        emergencyNumber: "119",
        resources: [
            CrisisResource(id: "suicidePrevention109", contacts: ["109"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Dutch with no region signal ("nl", "nl-SR", …): both countries' lines,
    /// then the worldwide directory once (server `NL_BE`).
    static let dutchSpeaking = CrisisResourceSet(
        emergencyNumber: "112",
        resources: netherlands.resources.filter { $0.id != "findahelpline" }
            + belgium.resources.filter { $0.id != "findahelpline" }
            + [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
    )

    /// Mainland China (region "cn") — the national psychological assistance
    /// hotline 12356 (National Health Commission, every province since
    /// 1 May 2025, at least 18 hours a day, hours set by each province).
    /// Emergency 120, the national number for medical emergencies; 112 is not
    /// dependable there.
    static let mainlandChina = CrisisResourceSet(
        emergencyNumber: "120",
        resources: [
            CrisisResource(id: "psychologicalAssistance12356", contacts: ["12356"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Taiwan (region "tw") — 119 for the ambulance and the fire service; no
    /// crisis line of its own yet, the worldwide directory.
    static let taiwan = CrisisResourceSet(
        emergencyNumber: "119",
        resources: [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
    )

    /// Hong Kong (region "hk") — 999; the worldwide directory.
    static let hongKong = CrisisResourceSet(
        emergencyNumber: "999",
        resources: [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
    )

    /// Macao (region "mo") — 999; the worldwide directory.
    static let macao = CrisisResourceSet(
        emergencyNumber: "999",
        resources: [CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])]
    )

    /// France (region "fr", and French without a region) — 3114, the
    /// national suicide prevention number, around the clock and free.
    /// Emergency 112.
    static let france = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "numero3114", contacts: ["3114", "3114.fr"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Italy (region "it", and Italian without a region) — Telefono Amico
    /// Italia, around the clock since September 2026, an ordinary Milan
    /// number. Emergency 112.
    static let italy = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "telefonoAmico", contacts: ["02 2327 2327", "telefonoamico.it"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Poland (region "pl", and Polish without a region) — 116 123 for
    /// adults in emotional crisis, 116 111 for children and young people,
    /// both around the clock, free and anonymous. Emergency 112.
    static let poland = CrisisResourceSet(
        emergencyNumber: "112",
        resources: [
            CrisisResource(id: "telefonZaufania116123", contacts: ["116 123"]),
            CrisisResource(id: "telefonZaufania116111", contacts: ["116 111", "116111.pl"]),
            CrisisResource(id: "findahelpline", contacts: ["findahelpline.com"])
        ]
    )

    /// Country sets reached by a region subtag, whatever the language
    /// (server `BY_REGION`). Russia has no set: no national line for adults
    /// with a primary source, so it keeps the worldwide directory.
    static let byRegion: [String: CrisisResourceSet] = [
        "at": austria,
        "be": belgium,
        "br": brazil,
        "ch": switzerland,
        "cn": mainlandChina,
        "de": germany,
        "fr": france,
        "hk": hongKong,
        "it": italy,
        "kr": southKorea,
        "mo": macao,
        "nl": netherlands,
        "pl": poland,
        "pt": portugal,
        "tw": taiwan,
        "us": unitedStates
    ]

    /// The first two-letter subtag after the language ("en-be" gives "be",
    /// "zh-hant-tw" gives "tw"), or `nil` for a bare language code.
    static func regionSubtag(_ tag: String) -> String? {
        for part in tag.split(separator: "-", omittingEmptySubsequences: false).dropFirst()
            where part.count == 2 && part.allSatisfy({ $0 >= "a" && $0 <= "z" })
        {
            return String(part)
        }
        return nil
    }

    /// Resolve a bundled set from a locale string, line for line the server's
    /// `crisisResourcesForLocale` (v1.51.0). Always returns SOMETHING
    /// actionable (never `nil`).
    public static func forLocale(_ locale: String?) -> CrisisResourceSet {
        let lc = (locale ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        // The web's folded Portuguese bundle, not a region signal.
        if lc == "pt-br" { return portugueseSpeaking }
        if let region = regionSubtag(lc), let set = byRegion[region] { return set }
        if ["at", "ch", "us", "br", "be", "kr"].contains(lc), let set = byRegion[lc] { return set }
        let language = lc.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if language == "de" { return germanSpeaking }
        if language == "pt" { return portugueseSpeaking }
        if language == "nl" { return dutchSpeaking }
        if language == "ko" { return southKorea }
        // French, Italian and Polish without a region the table knows: the
        // country where the language is mostly read, its line named with the
        // country, 112 first.
        if language == "fr" { return france }
        if language == "it" { return italy }
        if language == "pl" { return poland }
        return international
    }
}
