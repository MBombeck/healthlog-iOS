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
}
