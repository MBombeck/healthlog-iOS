import SwiftUI

/// Running text inside a card: the `prose` role, at most three lines, and
/// "Show more" under it when the text is longer.
///
/// A surface is a heading plus one sentence; what a server writes can be a
/// paragraph. The block keeps the card to three lines and puts the rest
/// behind the quiet link, so the text never decides how tall the page is. The
/// link stands only where lines are actually held back, which the block finds
/// out by measuring the whole text against the limited one at the same width.
public struct HLProseBlock: View {
    /// Lines shown before "Show more".
    public static let lineLimit = 3

    /// Whether the link stands: the whole text is taller than the limited one.
    /// Half a point of tolerance keeps rounding from offering an empty unfold.
    public nonisolated static func holdsBack(limited: CGFloat, whole: CGFloat) -> Bool {
        limited > 0 && whole > limited + 0.5
    }

    private let text: String
    @State private var isExpanded = false
    @State private var limitedHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: text)
                .hlText(.prose)
                .lineLimit(isExpanded ? nil : Self.lineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if !isExpanded { limitedHeight = height }
                }
                .background(alignment: .topLeading) { wholeTextProbe }
            if Self.holdsBack(limited: limitedHeight, whole: wholeHeight) {
                HLLinkButton(isExpanded ? "Show fewer" : "Show more", alignment: .leading, isExpanded: isExpanded) {
                    withHLAnimation(.easeInOut(duration: 0.25)) { isExpanded.toggle() }
                }
            }
        }
    }

    /// The whole text at the width of the visible one, drawn nowhere: it only
    /// reports its height.
    private var wholeTextProbe: some View {
        Text(verbatim: text)
            .hlText(.prose)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0 }
            .hidden()
            .accessibilityHidden(true)
    }
}

#Preview("HLProseBlock") {
    HLPage {
        HLSectionHeader("Rückblick", rank: .area)
        HLCard {
            HLProseBlock(
                "Diese Woche lag dein Blutdruck im Mittel bei 124 zu 79 mmHg und damit im Zielbereich. "
                    + "Der Ruhepuls ist um zwei Schläge gesunken, die Schlafdauer blieb stabil bei gut sieben Stunden. "
                    + "Du hast alle geplanten Einnahmen bestätigt."
            )
        }
        HLCard {
            HLProseBlock("Ein kurzer Satz braucht keinen Link.")
        }
    }
}
