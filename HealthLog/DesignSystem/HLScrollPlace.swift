import SwiftUI

/// How far down a page is read, kept where the page itself is not: turning a
/// wide window into a narrow one builds the page anew (#337). The place is
/// a share of the page's height, because the same card stands at another
/// height once the tiles stand in fewer columns.
@MainActor
public final class HLScrollPlace {
    fileprivate(set) var share: CGFloat = 0

    public init() {}
}

/// The arithmetic behind ``HLScrollPlace``.
public enum HLScrollPlaceMath {
    /// The share of the page above the visible part.
    public static func share(offset: CGFloat, contentHeight: CGFloat) -> CGFloat {
        guard contentHeight > 0 else { return 0 }
        return min(1, max(0, offset) / contentHeight)
    }

    /// Where a page of `contentHeight` stands for `share`, never past its end.
    public static func offset(share: CGFloat, contentHeight: CGFloat, containerHeight: CGFloat) -> CGFloat {
        min(max(0, share * contentHeight), max(0, contentHeight - containerHeight))
    }
}

public extension View {
    /// Keeps a scrolling page at `place` when its width changes and when it is
    /// built again. `nil` changes nothing.
    func hlKeepsScrollPlace(_ place: HLScrollPlace?) -> some View {
        modifier(HLScrollPlaceModifier(place: place))
    }
}

private struct HLScrollPlaceModifier: ViewModifier {
    let place: HLScrollPlace?
    @State private var position = ScrollPosition(edge: .top)
    /// Whether this page has taken up the kept place.
    @State private var isPlaced = false

    private struct Reading: Equatable {
        var offset: CGFloat
        var contentHeight: CGFloat
        var containerHeight: CGFloat
        var width: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Reading.self) { geometry in
                Reading(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    contentHeight: geometry.contentSize.height,
                    containerHeight: geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom,
                    width: geometry.containerSize.width
                )
            } action: { old, new in
                guard let place, new.contentHeight > 0, new.width > 0 else { return }
                guard isPlaced, old.width == new.width else {
                    isPlaced = true
                    guard place.share > 0 else { return }
                    position.scrollTo(y: HLScrollPlaceMath.offset(
                        share: place.share, contentHeight: new.contentHeight, containerHeight: new.containerHeight
                    ))
                    return
                }
                place.share = HLScrollPlaceMath.share(offset: new.offset, contentHeight: new.contentHeight)
            }
    }
}
