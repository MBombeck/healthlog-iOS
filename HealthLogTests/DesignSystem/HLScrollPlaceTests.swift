import Foundation
@testable import HealthLog
import Testing

/// #337: the place on a page survives a window that turns narrow.
@Suite("Scroll place over a resize")
struct HLScrollPlaceTests {
    @Test("the share of a page finds the same part on a longer one and back")
    func roundTrip() {
        let share = HLScrollPlaceMath.share(offset: 600, contentHeight: 2400)
        #expect(share == 0.25)
        #expect(HLScrollPlaceMath.offset(share: share, contentHeight: 4000, containerHeight: 900) == 1000)
        #expect(HLScrollPlaceMath.offset(share: share, contentHeight: 2400, containerHeight: 900) == 600)
    }

    @Test("the top stays the top, a pull beyond it counts as the top")
    func top() {
        #expect(HLScrollPlaceMath.share(offset: -80, contentHeight: 2000) == 0)
        #expect(HLScrollPlaceMath.offset(share: 0, contentHeight: 2000, containerHeight: 900) == 0)
    }

    @Test("never past the end, and a page that fits does not move")
    func end() {
        #expect(HLScrollPlaceMath.offset(share: 0.9, contentHeight: 1000, containerHeight: 900) == 100)
        #expect(HLScrollPlaceMath.offset(share: 0.5, contentHeight: 700, containerHeight: 900) == 0)
        #expect(HLScrollPlaceMath.share(offset: 10, contentHeight: 0) == 0)
    }
}
