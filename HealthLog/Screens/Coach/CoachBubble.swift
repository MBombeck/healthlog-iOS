import SwiftUI

/// One message of a Coach conversation, the same in the live sheet and in a
/// past conversation. The person's words stand at the trailing edge on the
/// recessed surface, the Coach's at the leading edge on its always dark one.
///
/// A bubble is as wide as its words and always leaves room on the other side,
/// so who speaks shows at a glance at every width.
struct CoachBubble: View {
    /// The room that stays free on the other side.
    static let freeSide: CGFloat = HLSpace.xxl

    let text: AttributedString
    let isUser: Bool

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: Self.freeSide) }
            Text(text)
                .hlText(.fieldText, status: isUser ? HLText.primary : HLColor.aiHeroInk)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, HLSpace.md)
                .padding(.vertical, HLSpace.sm)
                .background(isUser ? HLSurface.tertiary : HLColor.surfaceCanonicalDracula)
                .clipShape(RoundedRectangle(cornerRadius: HLRadius.md, style: .continuous))
            if !isUser { Spacer(minLength: Self.freeSide) }
        }
    }
}
