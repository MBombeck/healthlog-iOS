import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// #300: what a direct connection leaves out of Apple Health, and what is
/// owed once it ends.
@Suite("Direct connections: the list and what is owed (#300)")
struct HealthKitDirectSourceTests {
    private static let weight = "HKQuantityTypeIdentifierBodyMass"
    private static let systolic = "HKQuantityTypeIdentifierBloodPressureSystolic"
    private static let diastolic = "HKQuantityTypeIdentifierBloodPressureDiastolic"
    private static let withings = "com.withings.wiscaleng"

    private static func day(_ number: Int) -> Date {
        Date(timeIntervalSince1970: 1_790_000_000 + Double(number) * 86400)
    }

    private static func source(_ types: [String], since: Int = 0, until: Int? = nil) -> HealthKitDirectSource {
        HealthKitDirectSource(
            bundleID: "com.withings.wiScaleNG",
            types: types,
            since: day(since),
            until: until.map(day)
        )
    }

    private static func window(_ since: Int, _ until: Int? = nil) -> [String: [HealthKitDirectWindow]] {
        [withings: [stretch(since, until)]]
    }

    private static func stretch(_ since: Int, _ until: Int? = nil) -> HealthKitDirectWindow {
        HealthKitDirectWindow(since: day(since), until: until.map(day))
    }

    // MARK: - The wire

    private static func config(_ json: String) throws -> HealthKitSyncConfig {
        try JSONDecoder.hlDefault.decode(HealthKitSyncConfig.self, from: Data(json.utf8))
    }

    @Test("an entry it cannot read is no source, but its app is still listed")
    func decoding() throws {
        let list = try #require(try Self.config(#"""
        {"entries":[],"skipBundles":[
          {"bundleId":"com.withings.wiScaleNG","types":["HKQuantityTypeIdentifierBodyMass"],"since":"2026-12-01T00:00:00Z"},
          {"bundleId":"com.ouraring.Oura","types":["HKCategoryTypeIdentifierSleepAnalysis"]},
          "com.whoop.ios",
          {"bundleId":"fi.polar.polarflow","types":["x"],"since":"2026-12-01T00:00:00Z","until":"2026-12-10T00:00:00Z"}
        ]}
        """#).directSources)
        #expect(list.sources.map(\.bundleID) == ["com.withings.wiScaleNG", "fi.polar.polarflow"])
        #expect(list.sources.last?.until != nil)
        #expect(list.unreadableApps == ["com.ouraring.oura", "com.whoop.ios"])
        #expect(list.mayStillList("com.ouraring.oura"))
        #expect(!list.mayStillList(Self.withings))

        let nameless = try #require(try Self.config(#"{"entries":[],"skipBundles":[{"id":7}]}"#).directSources)
        #expect(nameless.mayStillList(Self.withings), "it could be any app")
    }

    @Test("no list, a broken list and the write-back")
    func absent() throws {
        for json in [#"{"entries":[]}"#, #"{"entries":[],"skipBundles":null}"#, #"{"entries":[],"skipBundles":"all"}"#] {
            #expect(try Self.config(json).directSources == nil)
        }
        let config = try Self.config(#"{"entries":[],"skipBundles":[]}"#)
        #expect(config.directSources == HealthKitDirectSourceList(sources: []))
        let sent = try #require(String(bytes: JSONEncoder().encode(config), encoding: .utf8))
        #expect(!sent.contains("skipBundles"))
    }

    @Test("no answer and no readable list keep the last list, a server without the feature empties it")
    func answers() async throws {
        let suite = "direct-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let list = HealthKitDirectSourceList(sources: [Self.source([Self.weight])])
        let none = HealthKitDirectSourceList.unsupported
        #expect(await HealthKitDirectSource.answer(defaults: defaults) { list } == nil, "nothing known about the server")
        #expect(await HealthKitDirectSource.answer(
            defaults: defaults,
            version: { ServerVersionInfo(version: "1.50.2") },
            fetch: { list }
        ) == none)
        #expect(KnownServerVersion.isAtLeast("1.50.2", defaults: defaults), "a new sign-in asks for the version itself")
        KnownServerVersion.record(
            ServerVersionInfo(version: "1.51.0", features: [HealthKitDirectSource.capability]),
            defaults: defaults
        )
        #expect(await HealthKitDirectSource.answer(defaults: defaults) { list } == list)
        #expect(await HealthKitDirectSource.answer(defaults: defaults) { nil } == nil, "a missing field ends no connection")
        #expect(await HealthKitDirectSource.answer(defaults: defaults) { throw HLError.offline } == nil)
    }

    // MARK: - Per type

    @Test("only the named types, a blood pressure only as a whole, never Apple's own")
    func windows() {
        let scale = [Self.source([Self.weight])]
        #expect(HealthKitDirectSource.windows(for: Self.weight, in: scale) == Self.window(0))
        #expect(HealthKitDirectSource.windows(for: Self.systolic, in: scale).isEmpty)

        let half = [Self.source([Self.systolic])]
        #expect(HealthKitDirectSource.windows(for: Self.systolic, in: half).isEmpty)
        let whole = [Self.source([Self.systolic, Self.diastolic])]
        #expect(HealthKitDirectSource.windows(for: Self.systolic, in: whole) == Self.window(0))
        #expect(HealthKitDirectSource.windows(for: Self.diastolic, in: whole) == Self.window(0))

        for bundle in ["com.apple.health", "com.apple.Health", "com.apple.health.3F2504E0-4F89-11D3-9A0C-0305E82C3301", ""] {
            let apple = HealthKitDirectSource(bundleID: bundle, types: [Self.weight], since: Self.day(0))
            #expect(HealthKitDirectSource.windows(for: Self.weight, in: [apple]).isEmpty)
        }
        #expect(HealthKitDirectSource.windows(for: Self.weight, in: [Self.source([Self.weight], since: 5, until: 4)]).isEmpty)
        // After a fault the same app comes again with a later stretch.
        let twice = [Self.source([Self.weight], since: 9), Self.source([Self.weight], since: 0, until: 5)]
        #expect(HealthKitDirectSource.windows(for: Self.weight, in: twice) == [Self.withings: [Self.stretch(0, 5), Self.stretch(9)]])
        // A blood pressure in two entries is left out where both cover it.
        let apart = [Self.source([Self.systolic], since: 0), Self.source([Self.diastolic], since: 2, until: 6)]
        #expect(HealthKitDirectSource.windows(for: Self.systolic, in: apart) == Self.window(2, 6))
        #expect(HealthKitDirectSource.windows(for: Self.diastolic, in: apart) == Self.window(2, 6))
    }

    @Test("only from the instant the connection delivers, by the end of the reading, and only that app")
    func leavesOut() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(5), at: Self.day(5))
        #expect(!state.leavesOut(app: Self.withings, end: Self.day(4)))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(5)))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(50)))
        #expect(!state.leavesOut(app: "com.other", end: Self.day(6)))
        #expect(!state.leavesOut(app: nil, end: Self.day(6)))
        state.apply([Self.withings: [Self.stretch(5, 8), Self.stretch(12)]], at: Self.day(13))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(8)))
        #expect(!state.leavesOut(app: Self.withings, end: Self.day(9)))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(12)))
    }

    // MARK: - What is owed

    @Test("what is left of a stretch beside others")
    func subtraction() {
        func pieces(_ window: HealthKitDirectWindow, _ others: HealthKitDirectWindow...) -> [String] {
            window.without(others).map { piece in
                func number(_ date: Date) -> Int {
                    Int((date.timeIntervalSince(Self.day(0)) / 86400).rounded())
                }
                return "\(number(piece.start))-\(piece.end.map { String(number($0)) } ?? "")\(piece.endIsOpen ? ")" : "]")"
            }
        }
        #expect(pieces(Self.stretch(0)) == ["0-]"])
        #expect(pieces(Self.stretch(0), Self.stretch(0)).isEmpty)
        #expect(pieces(Self.stretch(0), Self.stretch(0, 6)) == ["6-]"])
        #expect(pieces(Self.stretch(0), Self.stretch(9), Self.stretch(0, 6)) == ["6-9)"])
        #expect(pieces(Self.stretch(0), Self.stretch(3)) == ["0-3)"])
        #expect(pieces(Self.stretch(2, 5), Self.stretch(0, 1), Self.stretch(8)) == ["2-5]"])
        #expect(pieces(Self.stretch(2, 5), Self.stretch(3, 5)) == ["2-3)"])
        #expect(pieces(Self.stretch(2, 9), Self.stretch(3, 7), Self.stretch(4, 5)) == ["2-3)", "7-9]"])
    }

    @Test("a server that lost the feature: owed is what was left out since shortly before an app was last listed")
    func unsupported() {
        var untouched = HealthKitDirectSourceState()
        untouched.apply(Self.window(0), at: Self.day(0))
        untouched.apply([:], at: Self.day(1), isUnsupported: true)
        #expect(untouched.isEmpty)

        // Listed for a year, last seen on day 365: the year is there.
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(1))
        for day in [9, 4, 200, 364] {
            state.noteLeftOut(app: Self.withings, start: Self.day(day))
        }
        state.apply(Self.window(0), at: Self.day(365))
        state.apply([:], at: Self.day(366), isUnsupported: true)
        #expect(state.rules.isEmpty)
        #expect(state.gaps == [.init(app: Self.withings, start: Self.day(358), end: nil)])

        // A stretch that had ended was brought up to its end.
        var ended = HealthKitDirectSourceState()
        ended.apply(Self.window(0, 6), at: Self.day(20))
        ended.noteLeftOut(app: Self.withings, start: Self.day(2))
        ended.apply([:], at: Self.day(22), isUnsupported: true)
        #expect(ended.isEmpty)
    }

    @Test("an entry gone from the list means everything was deleted: all that was left out is owed")
    func gone() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(1))
        state.noteLeftOut(app: Self.withings, start: Self.day(4))
        state.apply(Self.window(0), at: Self.day(365))
        state.apply([:], at: Self.day(366))
        #expect(state.rules.isEmpty)
        #expect(state.gaps == [.init(app: Self.withings, start: Self.day(4), end: nil)])
    }

    @Test("an absent entry that may still be listed changes nothing")
    func unreadable() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(1))
        state.noteLeftOut(app: Self.withings, start: Self.day(1))
        let before = state
        state.apply([:], at: Self.day(2)) { _ in true }
        #expect(state == before)
    }

    /// The walk goes by the start of a reading and begins the length of the
    /// longest one earlier, for a night that began before the end and lasted
    /// beyond it.
    @Test("a connection that delivered up to a day owes what came later, however long ago that day was")
    func stopped() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(200))
        state.noteLeftOut(app: Self.withings, start: Self.day(2))
        state.apply(Self.window(0, 100), at: Self.day(200))
        let owed = [HealthKitDirectSourceState.Gap(app: Self.withings, start: Self.day(96), end: nil)]
        #expect(state.gaps == owed)
        // The same answer again owes nothing twice.
        state.apply(Self.window(0, 100), at: Self.day(201))
        #expect(state.gaps == owed)
    }

    @Test("an end and a new beginning in one answer owe the days between the two")
    func reconnected() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(8))
        state.noteLeftOut(app: Self.withings, start: Self.day(3))
        state.apply([Self.withings: [Self.stretch(0, 20), Self.stretch(30)]], at: Self.day(40))
        #expect(state.gaps == [.init(app: Self.withings, start: Self.day(16), end: Self.day(30), endInclusive: false)])
        #expect(state.rules[Self.withings]?.earliestSkipped == Self.day(3))
        // The new one ends as well; the old one stays as it is.
        state.apply([Self.withings: [Self.stretch(0, 20), Self.stretch(30, 50)]], at: Self.day(60))
        #expect(state.gaps.last == .init(app: Self.withings, start: Self.day(46), end: nil))
        #expect(state.gaps.count == 2)
    }

    @Test("after a reset a connection counts from the reset on, until the server names a later day")
    func afterReset() {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(20))
        state.noteLeftOut(app: Self.withings, start: Self.day(3))
        state = state.afterReset(at: Self.day(30))
        #expect(state.gaps.isEmpty)
        #expect(!state.leavesOut(app: Self.withings, end: Self.day(29)))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(30)))
        state.apply(Self.window(0), at: Self.day(31))
        #expect(!state.leavesOut(app: Self.withings, end: Self.day(29)), "the old day the server still names")
        #expect(state.gaps.isEmpty)
        state.apply(Self.window(33), at: Self.day(33))
        #expect(!state.leavesOut(app: Self.withings, end: Self.day(32)))
        #expect(state.leavesOut(app: Self.withings, end: Self.day(33)))
    }

    @Test("without a first list history waits a day, and never again after it")
    func waiting() {
        #expect(HealthKitDirectAnswerRecord().historyWaits(at: Self.day(0)))
        let waiting = HealthKitDirectAnswerRecord(waitingSince: Self.day(0))
        #expect(waiting.historyWaits(at: Self.day(0).addingTimeInterval(86399)))
        #expect(!waiting.historyWaits(at: Self.day(1)))
        #expect(!waiting.historyWaits(at: Self.day(-1)), "a clock set back does not start it over")
        #expect(!HealthKitDirectAnswerRecord(answered: true).historyWaits(at: Self.day(0)))
    }

    @Test("a walk settles page by page")
    func settling() throws {
        var state = HealthKitDirectSourceState()
        state.apply(Self.window(0), at: Self.day(2))
        state.noteLeftOut(app: Self.withings, start: Self.day(1))
        state.apply([:], at: Self.day(3))
        let first = try #require(state.gaps.first)
        state.settle(first, reachedBack: Self.day(5), inclusive: true)
        let second = try #require(state.gaps.first)
        #expect(second.end == Self.day(5))
        #expect(second.endInclusive)
        // A page read from the old state changes nothing.
        state.settle(first, reachedBack: Self.day(1), inclusive: false)
        #expect(state.gaps == [second])
        // At the start, but the instant itself is still to be read.
        state.settle(second, reachedBack: Self.day(1), inclusive: true)
        let third = try #require(state.gaps.first)
        state.settle(third, reachedBack: Self.day(1), inclusive: false)
        #expect(state.isEmpty)
    }
}
