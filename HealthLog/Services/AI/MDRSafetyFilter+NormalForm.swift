import Foundation

/// **One normal form of a text, read by every row of every language.**
///
/// A row describes a sentence, not its decoration. "Du hast **Diabetes**",
/// "Du hast „Diabetes“" and "Du hast Dia\u{00AD}betes" say the same thing, but
/// each of them used to slip past every row, because `\s+` does not match two
/// asterisks. Folding the text once, before any row runs, closes that for all
/// languages at the same time; a new language gets it for free.
///
/// The form also bounds the work: a run of digits longer than any dose or
/// reading is cut, so a row that starts with `\d+` cannot rescan it from every
/// position (4,000 digits used to take more than ten seconds).
extension MDRSafetyFilter {
    /// The longest run of digits and separators a row can need
    /// ("1,234,567.89").
    private static let longestNumber = 12

    private static let link =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"!?\[([^\]\n]{1,200})\]\([^)\s]{0,400}\)"#)

    private static let tag =
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: #"</?[A-Za-z][^<>\n]{0,80}>"#)

    /// Emphasis, code, strike-through and heading marks, and every quotation
    /// mark but the apostrophe, which needs a look at its neighbours.
    private static let decoration = Set("*_`~#\"“”„‟«»‹›「」『』《》〈〉｢｣".unicodeScalars)

    private static let apostrophes = Set("'’‘‚‛´".unicodeScalars)

    /// Compatibility forms folded (full-width digits, `㎎`), links and tags
    /// reduced to their words, decoration and invisible characters dropped,
    /// brackets and runs of spaces turned into one space, long digit runs cut.
    /// Sentence marks and line breaks stay.
    static func normalForm(of text: String) -> String {
        var plain = text
        if plain.contains("](") { plain = replace(link, in: plain, with: "$1") }
        if plain.contains("<") { plain = replace(tag, in: plain, with: "") }
        plain = joinEllipses(plain).precomposedStringWithCompatibilityMapping

        let scalars = Array(plain.unicodeScalars).filter { $0.properties.generalCategory != .format && !decoration.contains($0) }
        var form = String.UnicodeScalarView()
        var pendingSpace = false
        var numberLength = 0
        for (index, scalar) in scalars.enumerated() {
            let isNumberPart = scalar.properties.numericType == .decimal || scalar == "." || scalar == ","
            numberLength = isNumberPart ? numberLength + 1 : 0
            if numberLength > longestNumber { continue }
            if apostrophes.contains(scalar) {
                let isInWord = index > 0 && index + 1 < scalars.count
                    && scalars[index - 1].properties.isAlphabetic && scalars[index + 1].properties.isAlphabetic
                if isInWord { form.append("'") }
                continue
            }
            if isLineBreak(scalar) {
                form.append("\n")
                pendingSpace = false
                continue
            }
            if scalar.properties.isWhitespace || "()[]{}|".unicodeScalars.contains(scalar) {
                pendingSpace = true
                continue
            }
            if pendingSpace, let last = form.last, last != "\n" { form.append(" ") }
            pendingSpace = false
            form.append(scalar == "\u{2010}" ? "-" : scalar)
        }
        return String(form)
    }

    /// The normal form as the Chinese rows read it, `nil` when `text` holds no
    /// ideograph, so they never run on another language: Traditional
    /// characters turned Simplified, the spaces next to an ideograph dropped
    /// and a line break written as a sentence end.
    static func chineseForm(of text: String) -> String? {
        chineseForm(ofNormalForm: normalForm(of: text))
    }

    static func chineseForm(ofNormalForm form: String) -> String? {
        guard form.unicodeScalars.contains(where: \.properties.isIdeographic) else { return nil }
        let simplified = form.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? form
        var chinese = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in simplified.unicodeScalars {
            if scalar == " " {
                pendingSpace = true
                continue
            }
            if pendingSpace, let last = chinese.last, !last.properties.isIdeographic, !scalar.properties.isIdeographic {
                chinese.append(" ")
            }
            pendingSpace = false
            switch scalar {
            case "\n": chinese.append("。")
            case "妳": chinese.append("你")
            default: chinese.append(scalar)
            }
        }
        return String(chinese)
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\n" || scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}"
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// "Du hast … Diabetes" is one sentence, "Frag deinen Arzt … Du hast
    /// Diabetes" is two: an ellipsis before a lower-case letter is a pause,
    /// before anything else it ends the sentence.
    private static func joinEllipses(_ text: String) -> String {
        guard text.contains("…") || text.contains("..") else { return text }
        var joined = ""
        var rest = text[...]
        while let first = rest.first {
            guard first == "…" || rest.hasPrefix("..") else {
                joined.append(first)
                rest = rest.dropFirst()
                continue
            }
            rest = rest.drop { $0 == "…" || $0 == "." || $0 == " " }
            while joined.last == " " {
                joined.removeLast()
            }
            joined.append(rest.first?.isLowercase == true ? " " : ". ")
        }
        return joined
    }
}
