import CoreGraphics

/// Which parts of Dashboard say where the page is scrolled to (#337),
/// apart from XCTest so a unit test can hold the choice.
enum ScrollLandmarks {
    struct Element: Equatable {
        let id: String
        let frame: CGRect
    }

    /// The parts of a page's content carry these identifiers.
    static let prefixes = ["dashboard.", "tile."]

    /// Says nothing about the position: the avatar stands in the bar at every
    /// position, and the greeting is the top, which the case asks for itself.
    static let ignored: Set = ["dashboard.profile.avatar", "dashboard.greeting"]

    /// The identifiers of the parts whose middle is in `window` and that mark
    /// one place of the page. Left out are parts taller than half the window
    /// (the grid of charts is on screen over several screens of scrolling) and
    /// identifiers that stand in two places (the same metric in the tile row
    /// and as a chart). A part and its child under one identifier count once.
    static func visible(among elements: [Element], in window: CGRect) -> [String] {
        let marks = elements.filter { element in
            !element.frame.isEmpty && !ignored.contains(element.id) && prefixes.contains { element.id.hasPrefix($0) }
        }
        return Dictionary(grouping: marks, by: \.id).values.compactMap { same -> Element? in
            guard let largest = same.max(by: { $0.frame.height < $1.frame.height }),
                  same.allSatisfy({ $0.frame.intersects(largest.frame) }) else { return nil }
            return largest
        }
        .filter { mark in
            mark.frame.height <= window.height / 2
                && window.contains(CGPoint(x: mark.frame.midX, y: mark.frame.midY))
        }
        .map(\.id)
        .sorted()
    }
}
