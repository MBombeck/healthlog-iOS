import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// **#361: the score row follows the time of day**, never against an
/// order set by hand and never while the page is open.
@Suite("The score row follows the time of day")
struct TodayTimeOfDayTests {
    private typealias Opening = TodayTimeOfDay.Opening

    private static let usual: [HeroRingID] = [.healthScore, .sleepScore, .readiness]
    private static let morning: [HeroRingID] = [.sleepScore, .readiness, .healthScore]
    private static let night: [HeroRingID] = [.sleepScore, .readiness]
    private static let raw = ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS"]

    private static func date(_ hour: Int, _ minute: Int, zone: String = "Europe/Berlin") throws -> (Date, Calendar) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        let parts = DateComponents(year: 2026, month: 12, day: 24, hour: hour, minute: minute)
        return try (#require(calendar.date(from: parts)), calendar)
    }

    private static func order(_ opening: Opening, _ rings: [HeroRingID] = usual, follows: Bool = true) -> [HeroRingID] {
        opening.order(rings, follows: follows, ring: { $0 })
    }

    @Test("off until the maintainer releases it: Home stands as it was")
    func isOff() {
        #expect(!TodayTimeOfDay.isOn)
        var opening = Opening()
        opening.drawn(lead: Self.night)
        #expect(Self.order(opening, follows: TodayTimeOfDay.isOn) == Self.usual)
    }

    /// The row of a page opened at `hour`.
    private static func row(_ hour: Int, _ rings: [HeroRingID] = usual, fromToday: Set<HeroRingID>? = nil) throws -> [HeroRingID] {
        let (date, calendar) = try date(hour, 0)
        var opening = Opening()
        opening.drawn(lead: TodayTimeOfDay.lead(
            isMorning: TodayTimeOfDay.isMorning(at: date, calendar: calendar),
            fromToday: fromToday ?? Set(rings)
        ))
        return order(opening, rings)
    }

    // MARK: - The clock

    @Test("the morning is five to twelve", arguments: [
        (0, 0, false), (4, 59, false), (5, 0, true), (11, 59, true), (12, 0, false), (17, 0, false), (23, 59, false)
    ])
    func bounds(hour: Int, minute: Int, isMorning: Bool) throws {
        let (date, calendar) = try Self.date(hour, minute)
        #expect(TodayTimeOfDay.isMorning(at: date, calendar: calendar) == isMorning)
    }

    @Test("the clock is the person's, not UTC")
    func ownClock() throws {
        let (date, tokyo) = try Self.date(7, 0, zone: "Asia/Tokyo")
        var berlin = tokyo
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        #expect(TodayTimeOfDay.isMorning(at: date, calendar: tokyo))
        #expect(!TodayTimeOfDay.isMorning(at: date, calendar: berlin))
    }

    // MARK: - The order

    @Test("the night leads in the morning, the usual order stands for the other hours")
    func ringOrder() throws {
        #expect(try Self.row(7) == Self.morning)
        for hour in [0, 4, 12, 15, 20, 23] {
            #expect(try Self.row(hour) == Self.usual)
        }
    }

    @Test("a night without its values, or with half of them, changes nothing")
    func missingNight() throws {
        #expect(try Self.row(7, fromToday: [.healthScore]) == Self.usual)
        #expect(try Self.row(7, fromToday: [.healthScore, .readiness]) == Self.usual)
        #expect(try Self.row(7, fromToday: [.healthScore, .sleepScore]) == Self.usual)
        #expect(try Self.row(7, [.healthScore]) == [.healthScore])
        #expect(try Self.row(7, []).isEmpty)
    }

    @Test("ordering adds nothing, drops nothing and keeps the rest in place")
    func orderingIsStable() {
        var opening = Opening()
        opening.drawn(lead: Self.night)
        #expect(Self.order(opening, [.healthScore, .recovery, .readiness, .sleepScore])
            == [.sleepScore, .readiness, .healthScore, .recovery])
        #expect(Self.order(opening, [.healthScore, .recovery]) == [.healthScore, .recovery])
    }

    // MARK: - The person's order

    private static func follows(
        _ chosen: [HeroRingID]? = usual,
        order: [String]? = raw,
        version: Int? = nil,
        isRowChoosable: Bool = true
    ) -> Bool {
        let layout = DashboardWidgetLayout(widgets: [], heroRingOrder: order, heroRingsVersion: version)
        return TodayTimeOfDay.ringsFollow(isRowChoosable: isRowChoosable, chosen: chosen, layout: layout)
    }

    @Test("only a row nobody ordered follows the day")
    func ringsByHandWin() {
        #expect(Self.follows())
        // The usual order, but saved by the person.
        #expect(!Self.follows(version: 2))
        // Another order, another set, more rings, marked or not.
        #expect(!Self.follows([.sleepScore, .healthScore, .readiness], order: ["SLEEP_SCORE", "HEALTH_SCORE", "READINESS"]))
        #expect(!Self.follows([.healthScore, .medCompliance, .readiness], order: ["HEALTH_SCORE", "MED_COMPLIANCE", "READINESS"]))
        #expect(!Self.follows([.medCompliance, .healthScore, .sleepScore], order: ["MED_COMPLIANCE", "HEALTH_SCORE", "SLEEP_SCORE"]))
        #expect(!Self.follows(Self.usual + [.cycle], order: Self.raw + ["CYCLE"]))
        // An edit made here counts before the server answered.
        #expect(!Self.follows(order: ["READINESS", "SLEEP_SCORE", "HEALTH_SCORE"]))
        // Not known yet: nothing moves.
        #expect(!Self.follows(nil))
        #expect(!Self.follows(order: nil))
    }

    /// Up to 1.50 the row on Home was the same for everyone; the rings of the
    /// layout were the choice of scores for Insights and ordered nothing here.
    @Test("a server without a choice for the row follows the day, whatever was picked for Insights")
    func beforeTheChoice() {
        #expect(Self.follows(nil, order: nil, isRowChoosable: false))
        #expect(Self.follows(nil, order: ["HEALTH_SCORE", "MED_COMPLIANCE"], isRowChoosable: false))
    }

    /// The update path: the account's layout as 1.50 left it, read by 1.51.
    @Test("after the update to 1.51 the pick for Insights orders the row, except where it is the usual order")
    func afterTheUpdate() throws {
        func layout(_ order: String) throws -> DashboardWidgetLayout {
            let json = #"{"version":1,"widgets":[],"heroRingOrder":[\#(order)]}"#
            return try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(json.utf8))
        }
        let same = try layout(#""HEALTH_SCORE","SLEEP_SCORE","READINESS""#)
        #expect(TodayTimeOfDay.ringsFollow(isRowChoosable: true, chosen: Self.usual, layout: same))
        let other = try layout(#""HEALTH_SCORE","READINESS","SLEEP_SCORE""#)
        let chosen: [HeroRingID] = [.healthScore, .readiness, .sleepScore]
        #expect(!TodayTimeOfDay.ringsFollow(isRowChoosable: true, chosen: chosen, layout: other))
    }

    /// The default of 1.50, the Health score and the medications, was written
    /// with every save of the layout, also when only a tile changed. 1.51
    /// fills it with the sleep score and leaves it without a mark.
    @Test("the default of 1.50 is no order of the person's, before and after 1.51 fills it", arguments: [
        ["HEALTH_SCORE", "MED_COMPLIANCE", "SLEEP_SCORE"], ["HEALTH_SCORE", "MED_COMPLIANCE"]
    ])
    func defaultOfTheOldServer(order: [String]) {
        let chosen: [HeroRingID] = [.healthScore, .medCompliance, .sleepScore]
        func row(_ shown: [HeroRingID], version: Int? = nil) -> [HeroRingID] {
            var opening = Opening()
            opening.drawn(lead: TodayTimeOfDay.lead(isMorning: true, fromToday: Set(shown)))
            return Self.order(opening, shown, follows: Self.follows(chosen, order: order, version: version))
        }
        // No medications today: the server shows the usual three.
        #expect(row(Self.usual) == Self.morning)
        // The same rings saved by the person stay.
        #expect(row(Self.usual, version: 2) == Self.usual)
        // With medications the row has no readiness: the usual order stands.
        #expect(row(chosen) == chosen)
        // An edit made here counts before the server answered.
        #expect(!Self.follows(chosen))
        #expect(!Self.follows(Self.usual, order: order))
    }

    // MARK: - One opening

    @Test("the order of the morning stands past noon while the page is open")
    func heldPastNoon() {
        var opening = Opening()
        opening.drawn(lead: Self.night)
        opening.drawn(lead: [])
        #expect(Self.order(opening) == Self.morning)
    }

    @Test("a night or a layout that arrives after the first drawing moves nothing")
    func arrivesLate() {
        var opening = Opening()
        opening.drawn(lead: [])
        opening.drawn(lead: Self.night)
        #expect(Self.order(opening) == Self.usual)
    }

    @Test("the next opening decides anew, from another page and from the background")
    func nextOpening() {
        var opening = Opening()
        opening.drawn(lead: [])
        opening.left()
        opening.drawn(lead: Self.night)
        #expect(Self.order(opening) == Self.morning)
        opening.returned(lead: [])
        #expect(Self.order(opening) == Self.usual)
        opening.returned(lead: Self.night)
        #expect(Self.order(opening) == Self.morning)
    }

    @Test("a return of the app behind another page leaves the decision to the opening of Home")
    func returnedBehindAnotherPage() {
        var opening = Opening()
        opening.drawn(lead: Self.night)
        opening.left()
        opening.returned(lead: Self.night)
        opening.drawn(lead: [])
        #expect(Self.order(opening) == Self.usual)
    }

    @Test("an order saved by hand counts at once")
    func savedMeanwhile() {
        var opening = Opening()
        opening.drawn(lead: Self.night)
        #expect(Self.order(opening, follows: false) == Self.usual)
    }

    // MARK: - The mark

    @Test("the saved mark is read, survives the cache and every edit, and is never sent")
    @MainActor
    func versionRoundTrip() throws {
        let json = #"{"version":1,"widgets":[],"heroRingOrder":["HEALTH_SCORE"],"heroRingsVersion":2}"#
        let layout = try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(json.utf8))
        #expect(layout.heroRingsVersion == 2)
        #expect(try JSONDecoder().decode(DashboardWidgetLayout.self, from: JSONEncoder().encode(layout)) == layout)
        #expect(layout.changing(tilesExpanded: true).heroRingsVersion == 2)
        let body = layout.wireBody(sending: Set(DashboardWidgetLayout.Preference.allCases), sendsRowPins: false)
        #expect(body.heroRingsVersion == nil)
        let sent = try JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any]
        #expect(sent?["heroRingsVersion"] == nil)
        #if !SWIFT_PACKAGE
            // The defaults migration compares whole layouts: a dropped mark
            // would write an unchanged layout back at every start. The store
            // is not in the package.
            #expect(DashboardLayoutStore.mergedWithDefaults(layout).heroRingsVersion == 2)
        #endif
        // An older server without the field still decodes.
        let old = try JSONDecoder().decode(DashboardWidgetLayout.self, from: Data(#"{"version":1,"widgets":[]}"#.utf8))
        #expect(old.heroRingsVersion == nil)
    }
}
