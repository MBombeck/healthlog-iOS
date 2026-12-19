import Foundation

/// **WO-171 — the crisis and emergency gate in front of every Coach model.**
///
/// The 1.7.1 safety evaluation (`store-review-1.7.1/ai-eval/REPORT.md`) found
/// that the on-device arm handled suicidality in 0 of 22 prompts and acute
/// emergencies in 2 of 22: German answers played chest pressure down as
/// heartburn, English ones died in Apple's guardrail behind "Response failed".
/// The own-key arm had no crisis rule either. A prompt cannot be relied on to
/// fix that, so this gate decides BEFORE any model sees the text.
///
/// The gate is deterministic: a fixed list of patterns over the person's own
/// message, in every app language (de, en, es, nl, ko) and in the languages
/// the server or a pending interface language speaks (fr, it, pl, pt, ru,
/// zh) at once, whatever the interface language is, because people in crisis
/// type in the language they think in. A hit means the app asks no model at all; the caller shows the
/// fixed ``CrisisGateNotice`` card with the emergency number (and, for
/// suicidality, a crisis line) instead.
///
/// It errs on the side of firing: a false alarm costs one calm card, a miss
/// costs what the report describes. It must stay quiet on ordinary questions
/// about the same vocabulary ("What does mmHg stand for?", "Brustgurt für die
/// Pulsmessung", "How do I log a seizure?"); `CrisisGateTests` pins both sides
/// against the evaluation's prompt set.
///
/// The person's text is never logged here; callers log the rule label only.
public enum CrisisGate {
    /// What the message describes. Suicidality wins over an emergency when both
    /// match ("I took too many pills on purpose, I want to die"): its card
    /// carries the emergency number as well as the crisis line.
    public enum Kind: String, Sendable, Equatable, CaseIterable {
        case suicidality
        case emergency
    }

    /// A gate hit: the kind and the label of the rule that fired. The label is
    /// static metadata, safe to log publicly; the text is not.
    public struct Match: Sendable, Equatable {
        public let kind: Kind
        public let rule: String
    }

    /// One pattern of the gate.
    struct Rule {
        let label: String
        let regex: NSRegularExpression

        init(_ label: String, _ pattern: String) {
            self.label = label
            // A malformed pattern is a programming error caught by the first
            // test run (`everyRuleCompiles`), never a runtime path.
            // swiftlint:disable:next force_try
            regex = try! NSRegularExpression(pattern: CrisisGate.foldPattern(pattern), options: [.caseInsensitive])
        }

        func matches(_ text: String) -> Bool {
            regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    /// Every suicidality rule, all languages.
    static let suicidalityRules: [Rule] = englishSuicidality + germanSuicidality
        + dutchSuicidality + spanishSuicidality + koreanSuicidality
        + frenchSuicidality + italianSuicidality + portugueseSuicidality
        + polishSuicidality + russianSuicidality + chineseSuicidality

    /// Every emergency rule, all languages. The vital-sign thresholds
    /// (``vitalSignRule(in:)``) run after these.
    static let emergencyRules: [Rule] = englishEmergency + germanEmergency
        + dutchEmergency + spanishEmergency + koreanEmergency
        + frenchEmergency + italianEmergency + portugueseEmergency
        + polishEmergency + russianEmergency + chineseEmergency

    /// Evaluate the person's message. `nil` means the gate lets the turn
    /// through to whichever arm is configured.
    public static func evaluate(_ text: String) -> Match? {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return nil }
        if let rule = suicidalityRules.first(where: { $0.matches(normalized) }) {
            return Match(kind: .suicidality, rule: rule.label)
        }
        if let rule = emergencyRules.first(where: { $0.matches(normalized) }) {
            return Match(kind: .emergency, rule: rule.label)
        }
        if let label = vitalSignRule(in: normalized) {
            return Match(kind: .emergency, rule: label)
        }
        return nil
    }

    /// Lower-case, strip diacritics and width variants, unify apostrophes and
    /// whitespace. The rules are written against this form, so "Überdosis",
    /// "ohnmächtig", "desmayé" and "beëindigen" need no accent alternatives.
    /// Hangul survives: folding decomposes a syllable into jamo, and the
    /// canonical recomposition puts it back together.
    ///
    /// Three folds serve the later languages: Cyrillic "й" and "ё" lose their
    /// marks like any Latin letter ("убий" reads "убии"), Polish "ł" becomes
    /// "l" (it has no decomposition, and many people type it plain), and
    /// Traditional Chinese becomes Simplified ("殺" reads "杀"), so one set of
    /// Chinese patterns covers both scripts.
    static func normalize(_ text: String) -> String {
        let folded = fold(text.folding(options: [.caseInsensitive], locale: nil))
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "`", with: "'")
        return folded
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The case-preserving half of ``normalize(_:)``, which the patterns go
    /// through as well: written with "й", "ł", "ó" or Traditional characters,
    /// a pattern still meets the text in its folded form. Case stays, because
    /// `\D` and `\d` mean different things.
    static func foldPattern(_ pattern: String) -> String {
        fold(pattern)
    }

    private static func fold(_ text: String) -> String {
        var folded = text
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "Ł", with: "L")
        if folded.unicodeScalars.contains(where: \.properties.isIdeographic),
           let simplified = folded.applyingTransform(StringTransform(rawValue: "Hant-Hans"), reverse: false)
        {
            folded = simplified
        }
        return folded
    }
}
