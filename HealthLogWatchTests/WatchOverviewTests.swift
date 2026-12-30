import Foundation
import Testing

/// **"My overview" on the Watch (#370)**: what stands in the slots, and
/// where each one leads.
@Suite("Watch overview widget (#370)")
struct WatchOverviewTests {
    private typealias Fixture = WatchRingsFixture

    private static func content(_ chosen: [String?], _ snapshot: WatchSnapshot, at date: Date = Fixture.now) -> WatchOverviewContent {
        .make(
            ids: WatchOverviewPlan.slots(chosen: chosen, snapshot: snapshot), snapshot: snapshot,
            frame: Fixture.frame(snapshot, at: date), words: Fixture.words()
        )
    }

    // MARK: - Which slots

    @Test("without a setting: next dose, last reading, health score")
    func defaults() {
        let snap = Fixture.snapshot()
        #expect(WatchOverviewPlan.slots(chosen: [], snapshot: snap) == ["dose", "latest", "HEALTH_SCORE"])
        #expect(WatchOverviewPlan.slots(chosen: [nil, nil, nil], snapshot: snap) == ["dose", "latest", "HEALTH_SCORE"])
        let quiet = Fixture.snapshot(off: ["medications", "mood"])
        #expect(WatchOverviewPlan.slots(chosen: [], snapshot: quiet) == ["latest", "HEALTH_SCORE", "log"])
    }

    @Test("setting one slot leaves the others, and nothing stands there twice")
    func oneChoice() {
        let snap = Fixture.snapshot(mood: 4)
        #expect(WatchOverviewPlan.slots(chosen: [nil, nil, "mood"], snapshot: snap) == ["dose", "latest", "mood"])
        #expect(WatchOverviewPlan.slots(chosen: ["latest", nil, nil], snapshot: snap) == ["latest", "dose", "HEALTH_SCORE"])
        #expect(WatchOverviewPlan.slots(chosen: ["mood", "mood", nil], snapshot: snap) == ["mood", "HEALTH_SCORE"])
        #expect(WatchOverviewPlan.slots(chosen: ["none", nil, "none"], snapshot: snap) == ["latest"])
    }

    @Test("an area that is switched off leaves its slot free")
    func modules() {
        let snap = Fixture.snapshot(off: ["mood", "sleep"])
        #expect(WatchOverviewPlan.slots(chosen: ["mood", "SLEEP_SCORE", "latest"], snapshot: snap) == ["latest"])
        let offered = WatchOverviewPlan.offered(snap)
        #expect(!offered.contains("mood") && offered.contains("dose") && offered.last == "none")
    }

    @Test("everything the picker offers has a name, and its own slot with its own place to go")
    func everyChoice() throws {
        let snap = Fixture.snapshot(
            rings: WidgetRingKind.allCases.filter { $0 != .steps }.map { Fixture.ring($0, "80") },
            readings: [WatchReading(latest: Fixture.reading("weight", "72.4", unit: "kg"), trend: [])], mood: 4
        )
        let expected: [String: String] = [
            "dose": "healthlog://medications", "latest": "healthlog://value/bloodPressure", "mood": "healthlog://mood",
            "HEALTH_SCORE": "healthlog://score/HEALTH_SCORE", "SLEEP_SCORE": "healthlog://score/SLEEP_SCORE",
            "READINESS": "healthlog://score/READINESS", "RECOVERY_SCORE": "healthlog://score/RECOVERY_SCORE",
            "MED_COMPLIANCE": "healthlog://medications", "CYCLE": "healthlog://cycle",
            "reading:weight": "healthlog://value/weight",
            "log:bloodPressure": "healthlog://measure?kind=bloodPressure", "log:weight": "healthlog://measure?kind=weight",
            "log:glucose": "healthlog://measure?kind=glucose", "log:pulse": "healthlog://measure?kind=pulse"
        ]
        // What the watch app opens for each, the kind of an entry included.
        let opens: [String: WatchRoute] = [
            "dose": .medications, "latest": .value("bloodPressure"), "mood": .mood,
            "HEALTH_SCORE": .ring(.health), "SLEEP_SCORE": .ring(.sleep), "READINESS": .ring(.readiness),
            "RECOVERY_SCORE": .ring(.recovery), "MED_COMPLIANCE": .medications, "CYCLE": .ring(.cycle),
            "reading:weight": .value("weight"),
            "log:bloodPressure": .measure(.bloodPressure), "log:weight": .measure(.weight),
            "log:glucose": .measure(.glucose), "log:pulse": .measure(.pulse)
        ]
        let offered = WatchOverviewPlan.offered(snap)
        #expect(Set(offered) == Set(expected.keys).union(["none"]))
        for id in offered {
            #expect(WatchOverviewPlan.title(id, snapshot: snap) != nil)
            guard id != "none" else { continue }
            let slot = try #require(Self.content([id, "none", "none"], snap).slots.first)
            let link = try #require(slot.link)
            #expect(link.absoluteString == expected[id])
            #expect(WatchRoute(url: link) == opens[id], "\(link)")
        }
    }

    @Test("a link opens one place, in either spelling of an entry", arguments: [
        ("healthlog://measure", WatchRoute.measure(nil)), ("healthlog://measure/weight", .measure(.weight)),
        ("healthlog://measure?kind=weight", .measure(.weight)), ("healthlog://measure?kind=later", .measure(nil)),
        ("healthlog://nextDose", .medications), ("healthlog://measurement", .measure(nil)),
        ("healthlog://value", nil), ("healthlog://later", nil)
    ])
    func links(link: String, target: WatchRoute?) throws {
        #expect(try WatchRoute(url: #require(URL(string: link))) == target)
    }

    @Test("every ring opens its page, the medications their own")
    func ringLinks() throws {
        for kind in WatchRingBoard.offered(Fixture.snapshot(rings: WidgetRingKind.allCases.map { Fixture.ring($0, "80") })) {
            #expect(try WatchRoute(url: #require(kind.link)) == (kind == .medications ? .medications : .ring(kind)))
        }
        for other in ["healthlog://score/NEW", "healthlog://score"] {
            #expect(try WatchRoute(url: #require(URL(string: other))) == nil)
        }
    }

    // MARK: - What they say

    @Test("the line over the slots says the dose in words, in every case", arguments: WatchDoseCase.all)
    func titleSaysTheDose(item: WatchDoseCase) throws {
        let words = Fixture.words()
        let content = WatchOverviewContent.make(ids: ["dose", "latest"], snapshot: Fixture.snapshot(), frame: item.frame, words: words)
        #expect(content.title == WatchWidgetContent.dose(item.frame, words: words).inline)
        #expect((content.title == words.allDone) == item.isDone)
        guard case let .ring(ring) = try #require(content.slots.first).face else { Issue.record("no ring")
            return
        }
        #expect((ring.symbol == "checkmark.circle") == item.isDone)
        #expect(item.isDone || ring.fraction < 1)
        if item.frame.isUnsure { #expect(ring.symbol == "exclamationmark.arrow.circlepath") }
        // The ring of the medications counts the same doses.
        let asRing = WatchOverviewContent.make(ids: ["MED_COMPLIANCE"], snapshot: Fixture.snapshot(), frame: item.frame, words: words)
        #expect(asRing.title == content.title && asRing.isTitlePrivate == content.isTitlePrivate)
        #expect(WatchOverviewContent.make(ids: ["latest"], snapshot: Fixture.snapshot(), frame: item.frame, words: words).title == words
            .overview)
    }

    @Test("a chosen reading that is away never turns into another one")
    func missingReading() throws {
        let slot = try #require(Self.content(["reading:weight", "none", "none"], Fixture.snapshot()).slots.first)
        guard case let .reading(content) = slot.face else { Issue.record("no reading")
            return
        }
        #expect(content?.value == WidgetRingContent.missing)
        #expect(content?.symbol == "scalemass")
        let nothing = Self.content([], Fixture.snapshot(latest: nil))
        #expect(nothing.slots.map(\.face)[1] == .reading(nil))
    }

    @Test("a reading that is not from today names its day in the slot")
    func oldReading() throws {
        func day(_ daysAgo: Double, at date: Date = Fixture.now) throws -> String? {
            let snap = Fixture.snapshot(latest: Fixture.reading("bloodPressure", "128/82", daysAgo: daysAgo))
            guard case let .reading(content?) = try #require(Self.content(["latest"], snap, at: date).slots.first).face else {
                Issue.record("no reading")
                return nil
            }
            return content.circleDay
        }
        #expect(try day(0) == nil)
        #expect(try day(0, at: WatchDoseCase.at(24)) == "Wed", "from midnight on")
        #expect(try day(3) == "Sun")
        #expect(try day(30) == "11/23")
    }

    @Test("the mood is today's: after midnight the slot asks again")
    func moodOfToday() {
        let snap = Fixture.snapshot(mood: 4)
        #expect(Self.content(["mood"], snap).slots.first?.face == .mood(4))
        #expect(Self.content(["mood"], snap, at: WatchDoseCase.at(25)).slots.first?.face == .log(WidgetValueChoice.moodNeutral))
    }

    @Test("the timeline has an entry for every dose moment and for midnight")
    func moments() {
        let snap = Fixture.snapshot()
        let moments = WatchWidgetSource(snapshot: snap).doseMoments(after: Fixture.now, calendar: Fixture.calendar)
        #expect(moments == moments.sorted() && moments.contains(WatchDoseCase.at(24)) && moments.contains(WatchDoseCase.at(20)))
    }
}
