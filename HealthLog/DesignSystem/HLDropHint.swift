import SwiftUI

/// The answer of a surface to something dragged over it: a frame in the
/// accent and one line that says what letting go does. It lies over the
/// content without moving it and takes no touches.
private struct HLDropHint: ViewModifier {
    let title: LocalizedStringKey
    let systemImage: String
    let isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shape = RoundedRectangle(cornerRadius: HLRadius.lg, style: .continuous)

    func body(content: Content) -> some View {
        content.overlay {
            ZStack {
                if isShown {
                    hint.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : HLMotion.smooth, value: isShown)
            .allowsHitTesting(false)
            // Whoever drags sees it; the same upload has its button in the bar.
            .accessibilityHidden(true)
        }
    }

    private var hint: some View {
        Self.shape
            .fill(HLAccent.userBrandTint.opacity(0.08))
            .overlay { Self.shape.strokeBorder(HLAccent.userBrandTint, lineWidth: 2) }
            .overlay {
                Label(title, systemImage: systemImage)
                    .hlText(.rowTitle)
                    .padding(.horizontal, HLSpace.lg)
                    .padding(.vertical, HLSpace.md)
                    .background(HLSurface.secondary, in: .capsule)
            }
            .padding(HLSpace.sm)
    }
}

public extension View {
    /// Frames the view while `isShown` and says what dropping here does. Put
    /// it on the view that carries the `dropDestination`, with the state its
    /// `isTargeted` sets.
    func hlDropHint(_ title: LocalizedStringKey, systemImage: String, isShown: Bool) -> some View {
        modifier(HLDropHint(title: title, systemImage: systemImage, isShown: isShown))
    }
}
