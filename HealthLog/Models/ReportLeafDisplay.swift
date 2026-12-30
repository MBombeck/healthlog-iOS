import Foundation

/// Human-readable labels for the report-selection leaf ids.
///
/// **This is a label lookup, never a vocabulary.** The set of selectable leaves
/// comes exclusively from `GET /api/meta/capabilities` →
/// ``ServerCapabilities/Share/leaves``; nothing here decides what may be
/// chosen. Every resolution path ends in a humanised fallback derived from the
/// id itself, so a leaf the server adds tomorrow renders as words on a build
/// shipped today instead of vanishing or crashing.
///
/// Resolution order, most specific first:
///  1. The id is a server `MeasurementType` token this build already knows —
///     reuse the metric's existing localized title (``MetricKind/displayName``),
///     so a leaf and its dashboard tile can never disagree on what it is called.
///  2. A `report.leaf.<ID>` entry in `Localizable.xcstrings` — how the 14
///     structured sections (`LAB_RESULTS`, `MEDICATION_LIST`, …) get their DE/EN
///     wording. Resolved dynamically by id, so the catalogue is data, not a
///     `switch` that would have to enumerate the vocabulary.
///  3. The server's own name (`share.labels`, server 1.51).
///  4. Humanised id (`MEDICATION_LIST` → `Medication list`), so a leaf nobody
///     named is still seen by whoever shares it.
public enum ReportLeafDisplay {
    /// Localized label for one leaf id. `labels` are the server's names.
    public static func label(for leaf: String, labels: [String: String] = [:]) -> String {
        ServerName.shown(own: ownName(leaf), label: labels[leaf]) ?? humanized(leaf)
    }

    private static func ownName(_ leaf: String) -> String? {
        // The two pressures are leaves of their own; the metric names both alike.
        switch leaf {
        case "BLOOD_PRESSURE_SYS": String(localized: "timeline.values.bloodPressureSys")
        case "BLOOD_PRESSURE_DIA": String(localized: "timeline.values.bloodPressureDia")
        default: ServerName.measurement(leaf) ?? ServerName.catalog("report.leaf.\(leaf)")
        }
    }

    /// `MEDICATION_ADMINISTRATIONS` → `Medication administrations`. The last
    /// line of defence: readable, honest, and never wrong about the scope
    /// because it is the id itself.
    static func humanized(_ leaf: String) -> String {
        let words = leaf
            .split(separator: "_")
            .map { $0.lowercased() }
            .joined(separator: " ")
        guard let first = words.first else { return leaf }
        return first.uppercased() + words.dropFirst()
    }
}
