// App target symbols, not in the SPM library.
#if !SWIFT_PACKAGE

    import CoreGraphics
    @testable import HealthLog
    import SwiftUI
    import Testing

    /// #342: the medication cards stand in the grid of text cards.
    @MainActor
    @Suite("Medication card grid")
    struct MedicationCardGridTests {
        /// The content width of the medications page in a window's detail.
        private func content(_ width: CGFloat) -> CGFloat {
            HLPage<EmptyView>.contentWidth(containerWidth: width, width: .surface)
        }

        @Test("One column on every phone and in a narrow window", arguments: [CGFloat(320), 402, 440, 466, 540, 600, 647])
        func compact(width: CGFloat) {
            let grid = ActiveMedicationsSection.grid(.large)
            #expect(grid.columns(width: content(width), itemCount: 6) == 1)
            #expect(grid.tileWidth(width: content(width), count: 1) == width - 2 * HLLayout.pageMargin)
            #expect(HLLayout.actionWidthLimit(pageContentWidth: content(width)) == nil)
        }

        @Test("Two, then three cards beside each other", arguments: [
            (CGFloat(648), 2), (669, 2), (744, 2), (834, 2), (951, 2), (963, 2), (964, 3), (1056, 3), (1376, 3), (1770, 3)
        ])
        func wide(width: CGFloat, columns: Int) {
            let grid = ActiveMedicationsSection.grid(.large)
            #expect(grid.columns(width: content(width), itemCount: 6) == columns)
            #expect(grid.tileWidth(width: content(width), count: columns) >= HLLayout.module)
            #expect(HLLayout.actionWidthLimit(pageContentWidth: content(width)) == HLLayout.actionMaxWidth)
        }

        @Test("The skeleton closes its rows in every column count", arguments: [CGFloat(402), 744, 1056])
        func skeletonRows(width: CGFloat) {
            let count = MedicationsSkeletonContent.cardCount
            let columns = ActiveMedicationsSection.grid(.large).columns(width: content(width), itemCount: count)
            #expect(count.isMultiple(of: columns))
        }

        @Test("Accessibility sizes: at most two columns, one from AX3 on")
        func accessibilitySizes() {
            #expect(ActiveMedicationsSection.grid(.accessibility1).columns(width: 1248, itemCount: 6) == 2)
            #expect(ActiveMedicationsSection.grid(.accessibility3).columns(width: 1248, itemCount: 6) == 1)
        }

        @Test("Outside a page nothing is capped")
        func outsidePage() {
            #expect(HLLayout.actionWidthLimit(pageContentWidth: nil) == nil)
        }
    }
#endif
