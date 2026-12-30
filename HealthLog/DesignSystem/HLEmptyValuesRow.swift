import SwiftUI

/// The metrics of a grid that have nothing to show, in one quiet line at its
/// end ("No current values: Body fat and VO₂ max") with the way to log one.
///
/// It takes the place of tiles that would stand there with a dash. A grid
/// wide enough for two cards uses it (``stands(contentWidth:)``); on the
/// phone the grid stays as it is.
struct HLEmptyValuesRow: View {
    /// The names, already localized, in the grid's order.
    let names: [String]
    let onLog: () -> Void

    /// Whether a grid this wide sums its empty metrics up: from two modules
    /// on. The width decides alone, not the text size.
    nonisolated static func stands(contentWidth: CGFloat) -> Bool {
        HLLayout.stage(width: contentWidth) > .single
    }

    /// How many names the line shows before it counts the rest.
    nonisolated static let shownNames = 3

    /// The names as one phrase in `locale`, each once. With `more` a long
    /// list names the first ``shownNames`` and counts the others ("Body fat,
    /// VO₂ max, Bone mass, and 14 more"); a single one left over is named.
    nonisolated static func phrase(
        _ names: [String],
        locale: Locale = .current,
        more: ((Int) -> String)? = nil
    ) -> String {
        var seen: Set<String> = []
        var parts = names.filter { seen.insert($0).inserted }
        if let more, parts.count > shownNames + 1 {
            parts = Array(parts.prefix(shownNames)) + [more(parts.count - shownNames)]
        }
        return parts.formatted(.list(type: .and).locale(locale))
    }

    var body: some View {
        if !names.isEmpty {
            HLAdaptiveStack(alignment: .firstTextBaseline, spacing: HLSpace.md) { stacked in
                Text("emptyValues.line \(Self.phrase(names, more: { String(localized: "emptyValues.more \($0)") }))")
                    .hlText(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    // Spoken in full: the count stands for names one cannot see.
                    .accessibilityLabel(Text("emptyValues.line \(Self.phrase(names))"))
                    .accessibilityIdentifier("emptyValues.line")
                if !stacked {
                    Spacer(minLength: HLSpace.sm)
                }
                HLLinkButton("Log", alignment: .leading, action: onLog)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("emptyValues.log")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#Preview("HLEmptyValuesRow") {
    HLPage {
        HLEmptyValuesRow(names: ["Body fat", "VO₂ max", "Bone mass"]) {}
    }
}
