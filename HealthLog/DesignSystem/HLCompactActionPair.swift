import SwiftUI

/// **Two compact actions at the end of a row**, after the system's pair of a
/// grey and a tinted button: the secondary one on a neutral grey fill with a
/// regular label in the secondary ink, the main one on a fill tinted with
/// the accent with a semibold label in the primary ink. Neither has a frame,
/// both are equally wide and high, and no new colour tells them apart: the
/// fill's depth and the label's weight do. For a list of small decisions (the ask card
/// on Home), where a filled button per row would be louder than its row.
///
/// The buttons draw 32 pt high with a radius of 8 and take a tap on 44 pt.
/// Every button is ``buttonWidth`` wide (76 pt at the standard text size),
/// in every row and every language, so the buttons stand in two columns down
/// a card. The width does not follow the label: a label has a budget, it
/// fits the button in every language and is never shrunk
/// (``labelFits(width:)``). At the accessibility sizes the two share the
/// offered width as equal halves, for a row that stands stacked.
///
/// The fills are drawn here instead of taken from `.bordered`: the system
/// style adds its own padding, and the row's text budget
/// (``HLAskRowBudget``) counts with the exact width of the pair.
struct HLCompactActionPair: View {
    let primaryTitle: String
    /// `nil` leaves the main action alone at the trailing edge, where it
    /// stands in every other row.
    let secondaryTitle: String?
    /// `true` shares the offered width equally instead of the fixed width:
    /// the stacked row of the accessibility sizes.
    var sharesWidth = false
    var isPending = false
    let onPrimary: () -> Void
    let onSecondary: () -> Void

    @ScaledMetric(relativeTo: .subheadline) private var visualHeight: CGFloat = HLCompactActionPair.baseVisualHeight
    /// The fixed width grows with the text, so a label fits at every size.
    @ScaledMetric(relativeTo: .caption) private var scaledWidth: CGFloat = HLCompactActionPair.buttonWidth

    /// The height the button draws at the standard text size.
    nonisolated static let baseVisualHeight: CGFloat = 32
    /// The least height that takes a tap.
    nonisolated static let hitHeight: CGFloat = HLHitTarget.minimum
    /// The width of every button at the standard text size, the web's (76
    /// by 32).
    nonisolated static let buttonWidth: CGFloat = 76
    /// The least room between a label and the button's edge.
    nonisolated static let labelInset: CGFloat = 4
    /// The corner radius of both buttons.
    nonisolated static let cornerRadius: CGFloat = HLSpace.sm
    /// How strongly the accent tints the main button's fill. Enough to
    /// stand apart from the grey beside it on the monochrome accent.
    nonisolated static let tintOpacity: Double = 0.22

    /// The main button's fill: the accent laid over the card at ``tintOpacity``.
    static var primaryFill: Color {
        HLAccent.primary.opacity(tintOpacity)
    }

    /// The secondary button's fill, the neutral grey of a recessed surface.
    static var secondaryFill: Color {
        HLSurface.tertiary
    }

    /// The label inks: primary on the tinted fill, secondary on the grey.
    static func labelInk(isPrimary: Bool) -> Color {
        isPrimary ? HLText.primary : HLText.secondary
    }

    /// The main label, the size of the row's state line and semibold: the
    /// buttons follow the row, they do not lead it, and a card of asks holds
    /// two text sizes. The label budget is measured in this face.
    static let labelFont: Font = HLTextRole.tileLabel.font
    /// The secondary label: the same size, regular.
    static let secondaryLabelFont: Font = HLTextRole.rowSubtitle.font

    /// Whether a label of `width` (measured at the standard text size)
    /// fits the button with its inset. The label budget: every label of
    /// every language has to.
    nonisolated static func labelFits(width: CGFloat) -> Bool {
        ceil(width) + labelInset * 2 <= buttonWidth
    }

    /// The width of the whole pair at a button width.
    nonisolated static func pairWidth(buttonWidth: CGFloat = buttonWidth, hasSecondary: Bool = true) -> CGFloat {
        hasSecondary ? buttonWidth * 2 + HLLayout.buttonGap : buttonWidth
    }

    var body: some View {
        Group {
            if sharesWidth {
                HLEqualWidthRow(spacing: HLLayout.buttonGap) {
                    buttons(width: nil)
                }
            } else {
                HStack(spacing: HLLayout.buttonGap) {
                    buttons(width: scaledWidth)
                }
            }
        }
        .disabled(isPending)
    }

    @ViewBuilder
    private func buttons(width: CGFloat?) -> some View {
        if let secondaryTitle {
            button(secondaryTitle, isPrimary: false, width: width, action: onSecondary)
                .accessibilityIdentifier("hl.compactAction.secondary")
        } else if width == nil {
            // The half the secondary action has in every other row.
            Color.clear.frame(height: 0)
        }
        button(primaryTitle, isPrimary: true, width: width, action: onPrimary)
            .accessibilityIdentifier("hl.compactAction.primary")
    }

    private func button(_ title: String, isPrimary: Bool, width: CGFloat?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(isPrimary ? Self.labelFont : Self.secondaryLabelFont)
                .foregroundStyle(Self.labelInk(isPrimary: isPrimary))
                .lineLimit(1)
                .padding(.horizontal, width == nil ? HLSpace.xs : 0)
                .frame(width: width)
                .frame(maxWidth: width == nil ? .infinity : nil, minHeight: visualHeight)
                .background(
                    isPrimary ? Self.primaryFill : Self.secondaryFill,
                    in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                )
                // Drawn at 32 pt, tapped on 44.
                .frame(minHeight: Self.hitHeight)
                .contentShape(Rectangle())
        }
        .hlPressable()
    }
}

/// **The text budget of a row with a compact pair** (the ask card, decided
/// on 27 Nov 2026 for both clients, #203): the server words a title of
/// at most ``titleCharacters`` and a state line of at most
/// ``metaCharacters`` characters, so that the row stands on one line on a
/// phone ``referenceWidth`` wide. The server guards the same numbers. Since
/// 28 Nov 2026 the app's row has no symbol (Alex): the text starts on the
/// card's reading edge, and the room the symbol took is the text's.
///
/// The state line is never cut. A longer title ends in "…". A text beyond
/// the budget is not cut to fit either: the card stacks.
enum HLAskRowBudget {
    static let titleCharacters = 14
    static let metaCharacters = 16
    /// The window the budget is measured against.
    static let referenceWidth: CGFloat = 360
    /// Room between the text and the pair.
    static let pairGap: CGFloat = 8

    /// The room the text has on one line, in a row `rowWidth` wide with the
    /// pair at its end.
    static func textRoom(rowWidth: CGFloat, pairWidth: CGFloat) -> CGFloat {
        max(0, rowWidth - pairGap - pairWidth)
    }
}

#Preview("HLCompactActionPair") {
    HLPage {
        HLCard {
            HLCompactActionPair(
                primaryTitle: "Take",
                secondaryTitle: "Later",
                onPrimary: {},
                onSecondary: {}
            )
            HLCompactActionPair(primaryTitle: "Open", secondaryTitle: "Later", sharesWidth: true, onPrimary: {}, onSecondary: {})
        }
    }
}
