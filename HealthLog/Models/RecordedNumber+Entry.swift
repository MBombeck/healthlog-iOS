import Foundation

/// **A form never changes a number nobody touched.**
///
/// A field opened with a stored number shortened for reading (0.125 as "0,12")
/// sent the shortened number back when only the note beside it changed. Two
/// rules keep the stored number whole:
///
/// - a field that shows the number as it is opens with ``entryText(_:locale:)``,
///   every digit of it;
/// - a field that has to round or convert it (°F, a fixed number of decimals)
///   sends the stored number for as long as its text is the one it opened with
///   (``entryValue(typed:prefilled:stored:parsed:)``).
public extension RecordedNumber {
    /// The stored number as an edit field shows it: every significant digit,
    /// the locale's decimal separator, no grouping. Empty for no number.
    static func entryText(_ value: Double?, locale: Locale = .current) -> String {
        guard let value else { return "" }
        return value.formatted(.number.precision(.significantDigits(1 ... 15)).grouping(.never).locale(locale))
    }

    /// What a field sends: the stored number while its text is still the one
    /// it opened with, else what was typed.
    static func entryValue(typed: String, prefilled: String, stored: Double?, parsed: Double?) -> Double? {
        if let stored, typed == prefilled { return stored }
        return parsed
    }
}
