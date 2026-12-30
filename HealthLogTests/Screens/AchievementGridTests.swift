@testable import HealthLog
import SwiftUI
import Testing

/// #260: the medallions stand on the app's one grid.
@Suite("AchievementGrid — columns at every width (#260)")
@MainActor
struct AchievementGridTests {
    private func columns(_ window: CGFloat, count: Int = 31, size: DynamicTypeSize = .large) -> Int {
        let content = min(HLLayout.readableWidth, window) - 2 * HLLayout.pageMargin
        return AchievementGrid<EmptyView>.layout(at: size).columns(width: content, itemCount: count)
    }

    @Test("Three across on every phone and on the folded Duo, whatever the count", arguments: [360, 375, 393, 402, 440, 466] as [CGFloat])
    func phone(window: CGFloat) {
        for count in 3 ... 40 {
            #expect(columns(window, count: count) == 3, "\(count) medallions at \(window)")
        }
    }

    @Test("Wide pages take four or five, never more", arguments: [540, 616, 637, 669, 744, 834, 1032, 1133, 1376] as [CGFloat])
    func wide(window: CGFloat) {
        #expect((4 ... 5).contains(columns(window)), "\(window)")
    }

    @Test("A 320 pt window takes two, so names keep their words")
    func narrow() {
        #expect(columns(320) == 2)
    }

    @Test("Two from the first accessibility size on, one from AX3 on")
    func accessibility() {
        #expect(columns(440, size: .accessibility1) == 2)
        #expect(columns(1376, size: .accessibility2) == 2)
        #expect(columns(440, size: .accessibility3) == 1)
    }

    @Test("A medallion never grows past the grid's cap")
    func tileWidth() {
        for window in [440, 669, 1376] as [CGFloat] {
            let content = min(HLLayout.readableWidth, window) - 2 * HLLayout.pageMargin
            let grid = AchievementGrid<EmptyView>.layout(at: .large)
            #expect(grid.tileWidth(width: content) <= HLLayout.tileMaxWidth)
        }
    }
}
