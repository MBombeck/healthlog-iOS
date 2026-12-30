import CoreGraphics

/// The arithmetic behind dragging an iPad window to a width (#337), apart
/// from XCTest so a unit test can hold it to what the simulator did.
///
/// A window that stands in the middle of the screen, as every window that
/// filled it does, keeps its middle while the corner is dragged: it changes by
/// two points for each point the grabber moves. Measured on the 13-inch iPad:
/// 756 pt to the left took the window from 1376 pt to its smallest (375, still
/// in the middle), 245 pt to the right from there to 859. A window that stands
/// elsewhere keeps its leading edge and changes point for point. So the travel
/// is worked out anew from the window's frame before every drag.
enum WindowDrag {
    /// How far the window's middle may miss the screen's to count as centred.
    static let centreTolerance: CGFloat = 4

    /// How far to move the trailing grabber so `window` becomes `width` wide.
    /// Never past the screen's trailing edge.
    static func travel(of window: CGRect, toWidth width: CGFloat, screenWidth: CGFloat) -> CGFloat {
        let isCentred = abs(window.midX - screenWidth / 2) <= centreTolerance
        let travel = (width - window.width) / (isCentred ? 2 : 1)
        return min(travel, screenWidth - window.maxX)
    }
}
