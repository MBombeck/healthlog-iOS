import Foundation
@testable import HealthLog
import Testing

/// Which rings a widget draws and what each says (#379).
@Suite("Widget rings: choice and content (#379)")
struct WidgetRingBoardTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .current
        return calendar
    }()

    /// 23 December 2026, 11:00 in Berlin.
    static let now = Date(timeIntervalSince1970: 1_798_020_000)
    static let yesterday = now.addingTimeInterval(-86400)

    static let words = WidgetRingWords(
        names: Dictionary(uniqueKeysWithValues: WidgetRingKind.allCases.map { ($0, "name-\($0.rawValue)") }),
        today: "today", lastNight: "last night", noValue: "no value", noGoal: "no goal", notToday: "not today",
        ofGoal: { "of \($0)" }, stepsSpoken: { "\($0) of \($1)" }, ownSelection: "own selection"
    )

    static func ring(
        _ kind: WidgetRingKind,
        value: String? = "66",
        band: String? = "yellow",
        isOnHome: Bool = true,
        readAt: Date = now
    ) -> WidgetRingGlance {
        WidgetRingGlance(
            kindRaw: kind.rawValue, name: "full", shortName: "short", value: value, fraction: 0.66, bandRaw: band,
            line: "a line", isOnHome: isOnHome, readAt: readAt
        )
    }

    static func snapshot(
        rings: [WidgetRingGlance] = [],
        steps: WidgetStepsGlance? = nil,
        score: WidgetSnapshot.HealthScoreGlance? = .init(score: 78, band: "green", resolvedAt: now),
        latest: WidgetSnapshot.LatestMeasurement? = nil,
        glances: [WidgetSnapshot.MetricGlance] = []
    ) -> WidgetSnapshot {
        WidgetSnapshot(
            nextDose: nil, compliance: .init(scheduled: 0, taken: 0), healthScore: score, latestMeasurement: latest,
            metricGlances: glances, rings: rings, steps: steps, generatedAt: now
        )
    }

    static func steps(_ total: Int, goal: Int?, day: Date = now) -> WidgetStepsGlance {
        WidgetStepsGlance(total: total, goal: goal, day: day, readAt: now)
    }

    static func item(_ kind: WidgetRingKind, _ snapshot: WidgetSnapshot, now: Date = now) -> WidgetRingItem {
        WidgetRingBoard.item(kind, snapshot: snapshot, words: words, now: now, calendar: calendar)
    }

    // MARK: The choice

    @Test("The kind a placed health score widget is stored under did not change")
    func kindIsStable() {
        #expect(WidgetKind.healthScore == "dev.healthlog.app.widgets.health-score")
    }

    @Test("Without a choice the sizes it always had keep to the health score, the new ones start with Home's row")
    func updatePath() {
        let snapshot = Self.snapshot(rings: [Self.ring(.sleep), Self.ring(.health), Self.ring(.readiness), Self.ring(.recovery)])
        #expect(WidgetRingBoard.kinds(chosen: [], startsWithOne: true, maximum: 3, snapshot: snapshot) == [.health])
        #expect(
            WidgetRingBoard.kinds(chosen: [], startsWithOne: false, maximum: 3, snapshot: snapshot)
                == [.sleep, .health, .readiness]
        )
    }

    @Test("A server without the rings knows the health score alone, and steps with a goal")
    func withoutTheFeatureKey() {
        #expect(WidgetRingBoard.offered(Self.snapshot()) == [.health])
        #expect(WidgetRingBoard.offered(Self.snapshot(steps: Self.steps(4960, goal: 8000))) == [.health, .steps])
        #expect(WidgetRingBoard.kinds(chosen: [], startsWithOne: false, maximum: 3, snapshot: Self.snapshot()) == [.health])
    }

    @Test("Steps and the cycle are never among the rings a widget starts with")
    func neverSuggested() {
        let snapshot = Self.snapshot(rings: [Self.ring(.cycle), Self.ring(.sleep)], steps: Self.steps(1, goal: 8000))
        #expect(WidgetRingBoard.homeRings(snapshot) == [.sleep])
        #expect(WidgetRingBoard.offered(snapshot).contains(.cycle))
        #expect(WidgetRingBoard.homeRings(Self.snapshot(rings: [Self.ring(.cycle)])) == [.health])
    }

    @Test("A choice is kept in its order, once each, up to the size, without a switched-off module")
    func choice() {
        let chosen = ["STEPS", "SLEEP_SCORE", "STEPS", "FUTURE", "MED_COMPLIANCE", "HEALTH_SCORE"]
        let snapshot = Self.snapshot()
        #expect(
            WidgetRingBoard.kinds(chosen: chosen, startsWithOne: true, maximum: 3, snapshot: snapshot)
                == [.steps, .sleep, .medications]
        )
        #expect(
            WidgetRingBoard.kinds(chosen: chosen, startsWithOne: true, maximum: 3, snapshot: snapshot) { $0 != .medications }
                == [.steps, .sleep, .health]
        )
    }

    @Test("Move, exercise and stand are no rings")
    func noActivityRings() {
        #expect(WidgetRingKind.allCases.map(\.rawValue) == HeroRingOrder.server + ["STEPS"])
    }

    private enum HeroRingOrder {
        static let server = ["HEALTH_SCORE", "SLEEP_SCORE", "READINESS", "RECOVERY_SCORE", "MED_COMPLIANCE", "CYCLE"]
    }

    // MARK: The rings of the server

    @Test("A ring of today shows its number in its band's colour, under its short name")
    func today() {
        let item = Self.item(.sleep, Self.snapshot(rings: [Self.ring(.sleep)]))
        #expect(item.value == "66" && item.name == "short" && item.detail == "last night")
        #expect(item.tone == .band(.fair) && item.fraction == 0.66)
        #expect(item.bandSymbol == "minus.circle")
        #expect(item.spoken.full.hasPrefix("short: 66, "))
        #expect(item.spoken.hidden == "short")
    }

    @Test("A value read yesterday is not today's: the bare track, no number, no band")
    func yesterday() {
        let item = Self.item(.sleep, Self.snapshot(rings: [Self.ring(.sleep, readAt: Self.yesterday)]))
        #expect(item.value == nil && item.fraction == 0 && item.tone == .notToday && item.bandSymbol == nil)
        #expect(item.detail == "not today" && item.line == nil)
        let score = Self.snapshot(score: .init(score: 78, band: "green", resolvedAt: Self.yesterday))
        #expect(Self.item(.health, score).tone == .notToday)
    }

    @Test("No value draws the empty track and says so")
    func missing() {
        for snapshot in [Self.snapshot(), Self.snapshot(rings: [Self.ring(.sleep, value: nil, band: nil)])] {
            let item = Self.item(.sleep, snapshot)
            #expect(item.value == nil && item.tone == .empty && item.fraction == 0 && item.detail == "no value")
        }
        #expect(Self.item(.sleep, Self.snapshot()).name == "name-SLEEP_SCORE")
    }

    @Test("The health score is the one the health score widget shows, its provenance spoken")
    func healthScore() {
        let snapshot = Self.snapshot(
            rings: [Self.ring(.health, value: "70", band: "red")],
            score: .init(score: 78, band: "green", resolvedAt: Self.now, configured: true)
        )
        let item = Self.item(.health, snapshot)
        #expect(item.value == "78" && item.tone == .band(.good) && item.name == "short")
        #expect(item.spoken.full.hasSuffix("own selection"))
    }

    // MARK: Steps

    @Test("Steps fill towards the goal, neutral in colour")
    func stepsRing() {
        let item = Self.item(.steps, Self.snapshot(steps: Self.steps(4960, goal: 8000)))
        #expect(item.fraction == 0.62 && item.tone == .neutral && item.bandSymbol == nil)
        #expect(item.value == 4960.formatted() && item.detail == "of \(8000.formatted())")
    }

    @Test("Past the goal the ring stays full and only the number grows")
    func pastTheGoal() {
        let item = Self.item(.steps, Self.snapshot(steps: Self.steps(12480, goal: 8000)))
        #expect(item.fraction == 1 && item.value == 12480.formatted())
    }

    @Test("Without a goal above zero steps are not offered; chosen before, they show the number", arguments: [nil, 0])
    func noGoal(goal: Int?) {
        let snapshot = Self.snapshot(steps: Self.steps(4960, goal: goal))
        #expect(!WidgetRingBoard.offered(snapshot).contains(.steps))
        let item = Self.item(.steps, snapshot)
        #expect(item.value == 4960.formatted() && item.fraction == 0 && item.detail == "no goal")
    }

    @Test("Yesterday's total never stands as today's")
    func stepsAcrossMidnight() {
        let item = Self.item(.steps, Self.snapshot(steps: Self.steps(9000, goal: 8000, day: Self.yesterday)))
        #expect(item.value == nil && item.fraction == 0 && item.detail == "no value")
    }

    @Test("The day total adds up the day's rows, the trend holds one total per finished day")
    func dayTotals() throws {
        let rows: [(date: Date, value: Double)] = [
            (Self.yesterday, 7000), (Self.now.addingTimeInterval(-7200), 1200), (Self.now, 3760.4), (Self.now, .nan)
        ]
        let steps = try #require(WidgetStepsGlance.make(rows: rows, goal: 6000, now: Self.now, calendar: Self.calendar))
        #expect(steps.total == 4960 && steps.goal == 6000 && steps.isToday(Self.now, calendar: Self.calendar))
        #expect(steps.trend.map(\.value) == [7000])
        #expect(WidgetStepsGlance.make(rows: [], goal: 6000, now: Self.now, calendar: Self.calendar) == nil)
    }

    // MARK: Hidden values

    @Test("While private values are hidden the arc and the band go too")
    func hidden() {
        let hidden = Self.item(.sleep, Self.snapshot(rings: [Self.ring(.sleep)])).hidden
        #expect(hidden.fraction == 0 && hidden.tone == .neutral && hidden.bandSymbol == nil && hidden.line == nil)
    }
}

/// The measurements the drawing was approved with (#379).
@Suite("Widget rings: arcs (#379)")
struct WidgetArcLayoutTests {
    private static let cases: [(size: WidgetArcLayout.Size, radii: [CGFloat])] = [
        (.small, [54.5, 35.5]), (.small, [55.5, 39, 22.5]),
        (.medium, [57, 35]), (.medium, [58, 41, 24]),
        (.large, [126]), (.large, [127, 89]), (.large, [128, 94, 60]), (.large, [129.5, 101.5, 73.5, 45.5]),
        (.lockScreen, [28.5, 16.5]), (.watch40, [27.5, 15.5]), (.watch46, [32, 18])
    ]

    @Test("Every arc has the radius of the drawing, and none touches its neighbour")
    func radii() throws {
        for (size, radii) in Self.cases {
            let count = radii.count
            let layout = try #require(WidgetArcLayout.make(size, count: count), "\(size) \(count)")
            #expect((0 ..< count).map(layout.radius) == radii, "\(size) \(count)")
            #expect(count == 1 || layout.gap >= layout.stroke * 0.64, "\(size) \(count)")
            #expect(count <= WidgetArcLayout.maximum(size))
        }
    }

    @Test("An arc never closes")
    func open() {
        #expect(WidgetArcLayout.sweep == 0.75)
    }

    @Test("More arcs than a size can tell apart are not drawn")
    func tooMany() {
        #expect(WidgetArcLayout.make(.small, count: 4) == nil)
        #expect(WidgetArcLayout.make(.large, count: 5) == nil)
        #expect(WidgetArcLayout.make(.lockScreen, count: 3) == nil)
    }

    @Test("The rectangles pick their own measurements by height")
    func rectangles() {
        #expect(WidgetArcLayout.rectangle(height: 72) == .lockScreen)
        #expect(WidgetArcLayout.rectangle(height: 69.5) == .watch40)
        #expect(WidgetArcLayout.rectangle(height: 80.5) == .watch46)
    }

    @Test("Other devices scale the whole drawing by the tighter side")
    func scale() {
        #expect(WidgetRingsView.scale(.medium, in: CGSize(width: 306, height: 126)) == 1)
        #expect(WidgetRingsView.scale(.medium, in: CGSize(width: 332, height: 138)) == CGFloat(332) / 306)
        #expect(WidgetRingsView.scale(.rectangle, in: CGSize(width: 160, height: 72)) == 1)
        #expect(WidgetRingsView.scale(.small, in: .zero) == 1)
    }
}
