import Foundation

/// HealthLog#1761 — the coach's evidence block, kept out of every prose the
/// app shows.
///
/// The server's coach prompt asks the model to close a reply with the numbers
/// it cited:
///
///     ---KEYVALUES---
///     Steps: 4200 [steps/day] (last 7 days)
///     ---END---
///
/// The coach route strips that block before the reply leaves the server
/// (`src/lib/ai/coach/keyvalues.ts`). The Insights prompt builder picked the
/// same rule up for its own model, so a daily briefing (seen in Polish) carried
/// the raw block inside `dailyBriefing.paragraph`, which passes the schema and
/// was shown as is. Briefings generated before the server fix stay in caches
/// and in the stored reads, so the app strips the block where it decodes
/// server prose, not only on fresh text.
///
/// The rule follows the server's parser: the block runs from the opening
/// marker to the closing one, or to the end of the text when the closing
/// marker is missing. Prose around it stays; a lone stray marker is dropped.
/// A text that was nothing but the block reads as empty, and every caller
/// already treats empty prose as "no text".
public enum AIEvidenceBlock {
    static let openMarker = "---KEYVALUES---"
    static let closeMarker = "---END---"

    /// `text` without any evidence block, trimmed where a block stood.
    /// Text without a marker comes back unchanged.
    public static func stripped(_ text: String) -> String {
        guard text.contains(openMarker) || text.contains(closeMarker) else { return text }
        var rest = Substring(text)
        var kept = ""
        while let open = rest.range(of: openMarker) {
            kept += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: closeMarker) else {
                rest = ""
                break
            }
            rest = afterOpen[close.upperBound...]
        }
        kept += rest
        // A stray closing marker without its opening one.
        kept = kept.replacingOccurrences(of: closeMarker, with: "")
        return tidy(kept)
    }

    /// `stripped(_:)` for an optional text.
    public static func stripped(_ text: String?) -> String? {
        text.map { stripped($0) }
    }

    /// Collapses the blank lines a removed block leaves behind and trims the
    /// ends, so the paragraph does not end in an empty line.
    private static func tidy(_ text: String) -> String {
        var lines: [Substring] = []
        var previousBlank = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let blank = line.allSatisfy(\.isWhitespace)
            if blank, previousBlank { continue }
            lines.append(line)
            previousBlank = blank
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
