import Foundation
@testable import HealthLog
import Testing

/// The slots of "My overview" (#370, #379).
@Suite("Widget overview (#370)")
struct WidgetOverviewPlanTests {
    private typealias Board = WidgetRingBoardTests

    private static func plain(_ id: String) -> WidgetOverviewSlot {
        WidgetOverviewSlot(id: id, symbol: "plus", name: id, value: "1", detail: nil, link: nil)
    }

    private static func ring(_ kind: WidgetRingKind) -> WidgetOverviewSlot {
        WidgetOverviewSlot(ring: Board.item(kind, Board.snapshot()))
    }

    @Test("Nobody has to set it up: dose, last reading, health score, and more with room")
    func defaults() {
        let three = WidgetOverviewPlan.defaults(
            maximum: 3, homeRings: [.health, .sleep], hasSteps: true, isMoodOn: true, isMedicationOn: true
        )
        #expect(three == ["dose", "latest", "HEALTH_SCORE"])
        let six = WidgetOverviewPlan.defaults(
            maximum: 6, homeRings: [.health, .sleep, .readiness], hasSteps: true, isMoodOn: true, isMedicationOn: true
        )
        #expect(six == ["dose", "latest", "HEALTH_SCORE", "SLEEP_SCORE", "READINESS", "STEPS"])
        let bare = WidgetOverviewPlan.defaults(
            maximum: 6, homeRings: [.health], hasSteps: false, isMoodOn: false, isMedicationOn: false
        )
        #expect(bare == ["latest", "HEALTH_SCORE", "log"])
    }

    @Test("Two or three rings stand on top of the large size, up to three lines under them")
    func ringsOnTop() {
        let plan = WidgetOverviewPlan.arrange([
            Self.plain("dose"), Self.ring(.health), Self.ring(.sleep), Self.plain("latest"), Self.ring(.steps), Self.plain("mood")
        ])
        #expect(plan.rings.map(\.kind) == [.health, .sleep, .steps])
        #expect(plan.lines.map(\.id) == ["dose", "latest", "mood"])
    }

    @Test("A single ring, or too much beside the rings, makes every slot a line")
    func everythingAsLines() {
        let one = [Self.ring(.health), Self.plain("a"), Self.plain("b")]
        #expect(WidgetOverviewPlan.arrange(one).rings.isEmpty)
        #expect(WidgetOverviewPlan.arrange(one).lines.map(\.id) == ["HEALTH_SCORE", "a", "b"])
        let full = [Self.ring(.health), Self.ring(.sleep)] + ["a", "b", "c", "d"].map(Self.plain)
        #expect(WidgetOverviewPlan.arrange(full).rings.isEmpty && WidgetOverviewPlan.arrange(full).lines.count == 6)
    }

    @Test("A reading slot names its metric, no other slot does")
    func readingIds() {
        #expect(WidgetOverviewPlan.readingKind(WidgetOverviewPlan.reading("weight")) == "weight")
        #expect(WidgetOverviewPlan.readingKind("latest") == nil)
    }

    @Test("The day of a reading is a word for today and yesterday, then a date")
    func dayWords() {
        let german = Locale(identifier: "de_DE")
        func day(_ daysAgo: Double) -> String {
            WidgetReadingAge.day(
                for: Board.now.addingTimeInterval(-daysAgo * 86400), now: Board.now, calendar: Board.calendar, locale: german
            )
        }
        #expect(day(0) == "heute" && day(1) == "gestern" && day(-1) == "heute")
        #expect(day(11).hasPrefix("12. Dez"))
    }
}
