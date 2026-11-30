import SwiftUI

/// Build 7 / item 7.1 — the dashboard tile's web-parity secondary stats: the
/// 7-/30-day average sub-row + the spoken-label clause that folds it (and the
/// target band) into VoiceOver. Split out of `HLDashboardTile.swift` so that
/// file stays under the `file_length` budget (the previews + context-line memo
/// already live in their own `HLDashboardTile+*` extensions). The averages come
/// pre-resolved from `DashboardTileTargetResolver`; the tile formats them with
/// the SAME `formatScalar` path as its headline value so units + rounding agree.
extension HLDashboardTile {
    /// `true` when at least one average window resolved. Drives the sub-row
    /// render + the spoken-label clause.
    var hasAverages: Bool {
        avg7 != nil || avg30 != nil
    }

    /// The "7 T 72,4 · 30 T 72,8" sub-row. Values run through the SAME
    /// `formatScalar` unit-conversion the headline uses, so the sub-row agrees
    /// with the value on units + rounding. The unit suffix is intentionally
    /// omitted (it already sits on the headline) — matching the web tile, whose
    /// avg sub-rows render the bare number.
    var averagesRow: some View {
        Text(averagesAttributed)
            .hlText(.rowSubtitle)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .monospacedDigit()
            .accessibilityIdentifier("tile.\(metric.kind.rawValue).averages")
    }

    private var averagesText: String {
        // "7d"/"30d" are the existing trend-chip window labels (de "7 T"/"30 T").
        // Interpolated into one localized resource so the "·" separator + the
        // two windows translate as a unit (no fragment concatenation).
        String(localized: "7d \(formattedAverage(avg7)) · 30d \(formattedAverage(avg30))")
    }

    /// The comparison line with each mean in the colour of the band the
    /// server gave it (1.50). The server's line says it in words, for the
    /// eye and for VoiceOver (``deviationSpokenClause``).
    private var averagesAttributed: AttributedString {
        var text = AttributedString(averagesText)
        var cursor = text.startIndex
        for (value, verdict) in [(avg7, deviation.avg7), (avg30, deviation.avg30)] {
            guard let range = text[cursor...].range(of: formattedAverage(value)) else { continue }
            if let color = verdict?.band?.color { text[range].foregroundColor = color }
            cursor = range.upperBound
        }
        return text
    }

    /// The server's line in the band's colour: under the value, in the row
    /// and in the full tile alike.
    func deviationLine(_ label: String, color: Color?) -> some View {
        Text(label)
            .foregroundStyle(color ?? HLText.secondary)
            .hlText(.rowSubtitle)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("tile.\(metric.kind.rawValue).deviation")
    }

    /// The same words for VoiceOver, before the averages.
    var deviationSpokenClause: String {
        deviation.line.map { " " + $0 + "." } ?? ""
    }

    /// Formats one average through the headline's `formatScalar` (unit-aware),
    /// or the em-dash when that window is empty.
    private func formattedAverage(_ value: Double?) -> String {
        guard let value else { return "—" }
        return formatScalar(value)
    }

    /// Spoken clause for the 7-/30-day averages + the in-range band. Empty when
    /// neither resolved, so the label reads exactly as before on plain tiles.
    var statsSpokenClause: String {
        var parts: [String] = []
        if let avg7 {
            parts.append(String(localized: "7-day avg \(formatScalar(avg7))"))
        }
        if let avg30 {
            parts.append(String(localized: "30-day avg \(formatScalar(avg30))"))
        }
        if let targetBand {
            parts.append(RangeBand.spokenShare(pct: targetBand.pctInRange))
        }
        guard !parts.isEmpty else { return "" }
        return " " + parts.joined(separator: ". ") + "."
    }
}
