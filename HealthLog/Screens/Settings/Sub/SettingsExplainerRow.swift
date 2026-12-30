import SwiftUI

/// One line of a page that explains (Siri & Shortcuts, Widgets and Apple
/// Watch): not a list entry, so title and text wrap instead of ending in "…",
/// in the row's title and detail type, with the symbol in the row's symbol
/// column.
struct SettingsExplainerRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey?

    var body: some View {
        HStack(alignment: .top, spacing: HLRowMetrics.gap) {
            HLRowGlyph(symbol: symbol, tint: HLAccent.userBrandTint)
            VStack(alignment: .leading, spacing: HLRowMetrics.labelSpacing) {
                HLRowTitle(Text(title))
                if let detail {
                    Text(detail)
                        .hlText(.rowSubtitle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
