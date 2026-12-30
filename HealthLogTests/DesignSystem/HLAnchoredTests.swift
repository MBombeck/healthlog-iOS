@testable import HealthLog
import SwiftUI
import Testing

/// Short choices and explanations open as a popover at their control in a
/// regular window and as the sheet they always were in a compact one
/// (#343).
@Suite("Anchored presentations")
struct HLAnchoredTests {
    private struct Row: Identifiable, Equatable {
        let id: Int
        var name = ""
    }

    @MainActor
    private final class Box {
        var item: Row?
        var binding: Binding<Row?> {
            Binding(get: { self.item }, set: { self.item = $0 })
        }
    }

    @Test("regular opens a popover, compact and unknown the sheet")
    func openingStyle() {
        #expect(HLAnchoredStyle.opening(sizeClass: .regular) == .popover)
        #expect(HLAnchoredStyle.opening(sizeClass: .compact) == .sheet)
        #expect(HLAnchoredStyle.opening(sizeClass: nil) == .sheet)
    }

    @Test("an open presentation keeps its style when the window changes class")
    func styleHolds() {
        #expect(HLAnchoredStyle.current(opened: .popover, sizeClass: .compact) == .popover)
        #expect(HLAnchoredStyle.current(opened: .sheet, sizeClass: .regular) == .sheet)
        #expect(HLAnchoredStyle.current(opened: nil, sizeClass: .regular) == .popover)
    }

    @Test(
        "anchored is a popover in a regular window and the given sheet in a compact one",
        arguments: [HLSheetSize.standard, .compact, .form, .fitted(height: 280)]
    )
    func sizing(compact: HLSheetSize) {
        let anchored = HLSheetSize.anchored(compact: compact)
        #expect(anchored.detents == compact.detents)
        #expect(HLSheetSizing.resolve(anchored, sizeClass: .regular) == .popover)
        #expect(!HLSheetSizing.popover.showsDragIndicator)
        for sizeClass in [UserInterfaceSizeClass.compact, nil] {
            #expect(HLSheetSizing.resolve(anchored, sizeClass: sizeClass) == HLSheetSizing.resolve(compact, sizeClass: sizeClass))
        }
    }

    @Test("a size is wrapped once, and only in a popover")
    func wrapping() {
        #expect(HLSheetSize.standard.anchored(false) == .standard)
        #expect(HLSheetSize.standard.anchored(true) == .anchored(compact: .standard))
        #expect(HLSheetSize.anchored(compact: .form).anchored(true) == .anchored(compact: .form))
        #expect(HLSheetSize.cover.anchored(true) == .cover)
    }

    @Test("a measured content keeps its height up to the ideal one, everything else takes that")
    func idealHeight() {
        #expect(HLAnchoredPopover.idealHeight(for: .fitted(height: 280)) == 280)
        #expect(HLAnchoredPopover.idealHeight(for: .anchored(compact: .fitted(height: 280))) == 280)
        #expect(HLAnchoredPopover.idealHeight(for: .formMeasured(height: 410)) == 410)
        #expect(HLAnchoredPopover.idealHeight(for: .fitted(height: 1500)) == HLAnchoredPopover.idealHeight)
        #expect(HLAnchoredPopover.idealHeight(for: .formMeasured(height: 1500)) == HLAnchoredPopover.idealHeight)
        #expect(HLAnchoredPopover.idealHeight(for: .formMeasured(height: nil)) == HLAnchoredPopover.idealHeight)
        #expect(HLAnchoredPopover.idealHeight(for: .standard) == HLAnchoredPopover.idealHeight)
    }

    @Test("only a popover that shows something goes without the cross")
    func cross() {
        #expect(!HLAnchoredPopover.showsClose(kind: .closeOnly, isPopover: true, reportsClose: false))
        #expect(HLAnchoredPopover.showsClose(kind: .closeOnly, isPopover: true, reportsClose: true))
        #expect(HLAnchoredPopover.showsClose(kind: .save, isPopover: true, reportsClose: false))
        #expect(HLAnchoredPopover.showsClose(kind: .closeOnly, isPopover: false, reportsClose: false))
    }

    @MainActor
    @Test("only the chosen element of a list presents")
    func selection() {
        let box = Box()
        box.item = Row(id: 1, name: "one")
        let first = HLAnchoredSelection.binding(box.binding, for: 1)
        let second = HLAnchoredSelection.binding(box.binding, for: 2)
        #expect(first.wrappedValue == Row(id: 1, name: "one"))
        #expect(second.wrappedValue == nil)

        // An element that is not chosen cannot clear another one's choice.
        second.wrappedValue = nil
        #expect(box.item?.id == 1)
        first.wrappedValue = nil
        #expect(box.item == nil)
    }

    @Test("a popover does not zoom out of its button")
    func zoom() {
        #expect(HLZoomTransitionRule.zooms(reduceMotion: false))
        #expect(!HLZoomTransitionRule.zooms(reduceMotion: false, isPopover: true))
        #expect(!HLZoomTransitionRule.zooms(reduceMotion: true))
    }
}
