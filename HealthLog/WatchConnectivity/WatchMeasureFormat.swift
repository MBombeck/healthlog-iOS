import Foundation

/// **Bughunt 5, N9 — the wrist shows the value in the wearer's locale.**
///
/// The crown readout was `String(format: "%.1f")`, which always writes a
/// point: a German watch read "70.5" where the app and the widget say
/// "70,5". Compiled into the watch app and the phone (tested there).
public enum WatchMeasureFormat {
    /// One decimal for a fractional step (weight, glucose in mmol/L), a whole
    /// number otherwise, in `locale`.
    public static func displayValue(_ value: Double, step: Double, locale: Locale = .autoupdatingCurrent) -> String {
        step < 1
            ? value.formatted(.number.precision(.fractionLength(1)).locale(locale))
            : value.rounded().formatted(.number.precision(.fractionLength(0)).grouping(.never).locale(locale))
    }

    /// #305 — one VoiceOver swipe on the crown readout: `value` moved by
    /// one `step` up or down, kept inside `range` and snapped to the step grid
    /// (ten swipes of 0.1 from 70 land on 71.0, not 70.99999).
    public static func adjusted(
        _ value: Double, step: Double, increment: Bool, in range: ClosedRange<Double>
    ) -> Double {
        guard step > 0 else { return min(max(value, range.lowerBound), range.upperBound) }
        let moved = value + (increment ? step : -step)
        let snapped = (moved / step).rounded() * step
        return min(max(snapped, range.lowerBound), range.upperBound)
    }
}
