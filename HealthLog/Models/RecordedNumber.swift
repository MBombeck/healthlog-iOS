import Foundation

/// How many digits a number somebody recorded is printed with.
///
/// The rule of the server's `recorded-number.ts`: a stored value keeps every
/// digit it holds (TSH 0.004 is not "0"), read back at twelve significant
/// digits so binary noise goes and nothing a person typed does. A value the
/// server converted from the printed unit keeps as many significant digits as
/// the printed figure had, at least three and never fewer than its own
/// integer digits, so 5.2 mmol/L reads 201 mg/dL.
public enum RecordedNumber {
    static let storedSignificantDigits = 12
    static let convertedMinSignificantDigits = 3
    static let maxFractionDigits = 20

    /// The value to print and the number of decimals it carries. `printed` is
    /// the figure the report printed when `value` was converted from it.
    public static func precision(_ value: Double, printed: Double? = nil) -> (value: Double, fractionDigits: Int) {
        guard value.isFinite, value != 0 else { return (value, 0) }
        var significant = storedSignificantDigits
        if let printed, printed.isFinite, printed != 0 {
            let integerDigits = max(1, shape(value).exponent + 1)
            significant = max(shape(printed).digits, convertedMinSignificantDigits, integerDigits)
        }
        let rounded = rounding(value, significantDigits: significant)
        let (digits, exponent) = shape(rounded)
        return (rounded, min(maxFractionDigits, max(0, digits - 1 - exponent)))
    }

    /// The number in `locale`, with every digit it holds.
    public static func text(_ value: Double, printed: Double? = nil, locale: Locale = .current) -> String {
        let (rounded, fractionDigits) = precision(value, printed: printed)
        return rounded.formatted(.number.precision(.fractionLength(fractionDigits)).locale(locale))
    }

    /// A figure computed from recorded numbers (a mean, a median): its usual
    /// `fractionDigits` at most, and as many more as three significant digits
    /// need, so the mean of TSH 0.004, 0.01 and 0.02 reads 0.0113, not 0.
    public static func statisticText(_ value: Double, fractionDigits: Int, locale: Locale = .current) -> String {
        var upper = max(0, fractionDigits)
        if value.isFinite, value != 0 {
            let exponent = Int(log10(abs(value)).rounded(.down))
            upper = min(maxFractionDigits, max(upper, convertedMinSignificantDigits - 1 - exponent))
        }
        return value.formatted(.number.precision(.fractionLength(0 ... upper)).locale(locale))
    }

    /// The most significant digits a bound somebody printed carries.
    static let printedLimitDigits = 6

    /// A limit beside a recorded number (a reference bound, a target edge),
    /// with every digit it was given: "≤ 0.014" next to 0.013, never
    /// "≤ 0.01". A bound the server converted into the reading's unit has no
    /// such digits (200 mg/dL is 5.17196793… mmol/L); it reads like a
    /// computed figure instead.
    public static func limitText(_ value: Double, fractionDigits: Int = 2, locale: Locale = .current) -> String {
        guard value.isFinite, value != 0,
              shape(rounding(value, significantDigits: storedSignificantDigits)).digits > printedLimitDigits else
        { return text(
            value,
            locale: locale
        ) }
        return statisticText(value, fractionDigits: fractionDigits, locale: locale)
    }

    private static func rounding(_ value: Double, significantDigits: Int) -> Double {
        // `String(format:)` without a locale prints the C spelling `Double` parses.
        Double(String(format: "%.\(max(0, significantDigits - 1))e", value)) ?? value
    }

    /// Significant digits and decimal exponent of a finite, nonzero number,
    /// read from its shortest spelling that parses back to the same value.
    private static func shape(_ number: Double) -> (digits: Int, exponent: Int) {
        let parts = "\(abs(number))".lowercased().split(separator: "e", maxSplits: 1)
        let mantissa = parts.first.map(String.init) ?? "0"
        let power = parts.count > 1 ? Int(parts[1]) ?? 0 : 0
        let halves = mantissa.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let integerPart = halves.first.map(String.init) ?? ""
        let fractionPart = halves.count > 1 ? String(halves[1]) : ""
        let all = Array(integerPart + fractionPart)
        guard let first = all.firstIndex(where: { $0 != "0" }),
              let last = all.lastIndex(where: { $0 != "0" }) else { return (1, 0) }
        return (last - first + 1, integerPart.count - first - 1 + power)
    }
}
