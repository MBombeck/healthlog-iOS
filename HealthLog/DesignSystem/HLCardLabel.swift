import SwiftUI

/// A small label inside a card, above the part of the card it names: a
/// kicker, not a section header.
///
/// A label between cards is an ``HLSectionHeader`` of rank `.group`; a label
/// inside a card is this one. `.hlFootnote` semibold in sentence case, like
/// every other header of the app, `HLText.secondary`, marked as a header for
/// VoiceOver, no room of its own.
///
/// Like every heading it stands on one line up to xxxLarge (``HLHeadingLine``)
/// and wraps only in the accessibility sizes; a line limit set around it
/// changes neither.
struct HLCardLabel: View {
    private let text: Text

    init(_ title: LocalizedStringKey) {
        text = Text(title)
    }

    /// For a label that is already final, such as a category name resolved
    /// at run time.
    init(verbatim title: String) {
        text = Text(verbatim: title)
    }

    var body: some View {
        text
            .font(.hlFootnote.weight(.semibold))
            .foregroundStyle(HLText.secondary)
            .hlHeadingLine()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}
