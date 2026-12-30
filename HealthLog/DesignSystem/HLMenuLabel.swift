import SwiftUI

/// The sign that says "this opens a choice menu". The one glyph for it: a
/// single chevron down means "unfolded" (``HLDisclosureChevron``,
/// ``HLLinkButton``).
struct HLMenuSign: View {
    static let symbol = "chevron.up.chevron.down"
    static let font: Font = .hlFootnote.weight(.semibold)

    var ink: Color = HLText.secondary

    var body: some View {
        Image(systemName: Self.symbol)
            .font(Self.font)
            .foregroundStyle(ink)
            .accessibilityHidden(true)
    }
}

/// The label of a menu that stands on its own, outside a form row
/// (``HLFormPicker``): the chosen value with the menu sign after it, in the
/// size and ink of a setting's value (``HLRowValue``). It takes the lines it
/// needs at every text size, so a choice is never cut.
///
/// The menu around it says to VoiceOver what is chosen; the sign is silent.
struct HLMenuLabel: View {
    /// How far a value that keeps one line may shrink before it would be cut.
    static let minimumScale: CGFloat = 0.7

    private let value: Text
    private let keepsOneLine: Bool

    /// `keepsOneLine` for a single word that would break inside itself: it
    /// shrinks instead.
    init(_ value: Text, keepsOneLine: Bool = false) {
        self.value = value
        self.keepsOneLine = keepsOneLine
    }

    init(_ value: LocalizedStringKey, keepsOneLine: Bool = false) {
        self.init(Text(value), keepsOneLine: keepsOneLine)
    }

    /// Lines the value may take: `nil` for as many as it needs.
    nonisolated static func lineLimit(keepsOneLine: Bool) -> Int? {
        keepsOneLine ? 1 : nil
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
            value
                .font(HLRowValue.Emphasis.setting.font)
                .foregroundStyle(HLRowValue.Emphasis.setting.tint)
                .multilineTextAlignment(.leading)
                .lineLimit(Self.lineLimit(keepsOneLine: keepsOneLine))
                .minimumScaleFactor(keepsOneLine ? Self.minimumScale : 1)
                .fixedSize(horizontal: false, vertical: true)
            HLMenuSign()
        }
    }
}

#Preview("HLMenuLabel") {
    VStack(alignment: .leading, spacing: HLLayout.cardGap) {
        Menu {} label: { HLMenuLabel(Text(verbatim: "Weihnachten")) }
        Menu {} label: { HLMenuLabel(Text(verbatim: "Wirkung: noch nicht beurteilt")) }
            .dynamicTypeSize(.accessibility3)
    }
    .padding(HLLayout.pageInsets)
}
