import Foundation
@testable import HealthLog
import Testing

/// M14 (bughunt 6): the cycle lane carries `pregnancy` and `postpartum`
/// stretches whose `label` is the code itself. The bar must read in words,
/// like the web (`timeline.item.pregnancy` / `.postpartum`), never the code.
@Suite("Timeline: pregnancy and postpartum are worded (M14)")
struct TimelinePregnancyWordingTests {
    @Test("both kinds decode and read as words, not as the code")
    func pregnancyKindsAreWorded() throws {
        let body = #"""
        [{"id":"pregnancy:1","kind":"pregnancy","start":"2026-01-10","end":"2026-10-01","open":false,"label":"pregnancy"},
         {"id":"postpartum:1","kind":"postpartum","start":"2026-10-02","end":null,"open":true,"label":"postpartum"}]
        """#
        let items = try JSONDecoder.hlDefault.decode([TimelineItem].self, from: Data(body.utf8))
        #expect(items.map(\.kind) == [.pregnancy, .postpartum])
        let wording = TimelineWording(read: nil, units: .standard)
        #expect(wording.words(items[0]) == String(localized: "timeline.item.pregnancy"))
        #expect(wording.words(items[1]) == String(localized: "timeline.item.postpartum"))
        #expect(wording.words(items[0]) != "pregnancy")
    }
}
