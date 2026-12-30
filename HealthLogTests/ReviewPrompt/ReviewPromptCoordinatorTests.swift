import Foundation
@testable import HealthLog
import Testing

/// Pins what the coordinator counts, stores, and asks the shell to look at.
@MainActor
@Suite("Review prompt coordinator")
struct ReviewPromptCoordinatorTests {
    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private static let day: TimeInterval = 86400
    private let calm = ReviewPromptMoment(isForegroundActive: true, isAtTabRoot: true)

    /// Lets the coordinator's own tasks run to their end.
    private func settle() async {
        for _ in 0 ..< 20 {
            await Task.yield()
        }
    }

    /// Ranges whose load the test releases by hand.
    @MainActor
    private final class FakeRanges: ReviewPromptRangeSource {
        private(set) var hasLoadedRanges: Bool
        private var waiting: [CheckedContinuation<Bool, Never>] = []

        init(loaded: Bool) {
            hasLoadedRanges = loaded
        }

        func loadRanges() async {
            hasLoadedRanges = await withCheckedContinuation { waiting.append($0) }
        }

        func finishLoad(succeeds: Bool = true) {
            for continuation in waiting {
                continuation.resume(returning: succeeds)
            }
            waiting = []
        }

        func band(for metric: ThresholdMetric) -> ThresholdRange? {
            hasLoadedRanges && metric == .weight ? ThresholdRange(min: 60, max: 90) : nil
        }
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "review-prompt-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeCoordinator(clock: Clock, defaults: UserDefaults? = nil) -> ReviewPromptCoordinator {
        ReviewPromptCoordinator(
            store: ReviewPromptStateStore(defaults: defaults ?? makeDefaults()),
            clock: { clock.now }
        )
    }

    /// Fourteen days of use behind it, the app open since this instant.
    private func makeDue(clock: Clock) -> ReviewPromptCoordinator {
        let coordinator = makeCoordinator(clock: clock)
        for index in 0 ..< 14 {
            if index > 0 { clock.now += Self.day }
            coordinator.noteAppInBackground()
            coordinator.noteAppActive()
        }
        return coordinator
    }

    private func note(
        _ kilograms: Double,
        on coordinator: ReviewPromptCoordinator,
        outcome: MedicationsStore.WriteOutcome = .success
    ) {
        coordinator.noteMeasurement(kind: .weight, value: .scalar(kilograms), glucoseContext: nil, outcome: outcome)
    }

    // MARK: Days and occasions

    @Test("A day counts when the app becomes active, once")
    func countsDays() {
        let clock = Clock()
        let coordinator = makeCoordinator(clock: clock)
        #expect(coordinator.state == ReviewPromptState(), "nothing is stored before the app was open")
        coordinator.noteAppActive()
        coordinator.noteAppActive()
        #expect(coordinator.state.usedDays == 1)
        clock.now += Self.day
        coordinator.noteAppActive()
        #expect(coordinator.state.usedDays == 2)
    }

    @Test("A clean, server-confirmed value asks the shell to look, but not before the fourteenth day")
    func cleanValueAsks() {
        let clock = Clock()
        let early = makeCoordinator(clock: clock)
        early.noteAppActive()
        early.recordCapture(flagged: false, outcome: .success)
        #expect(!early.hasPendingRequest)

        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: false, outcome: .queued)
        #expect(!coordinator.hasPendingRequest, "a queued save is no occasion")
        #expect(coordinator.state.quietUntil == nil, "and no reason to be quiet")
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(coordinator.hasPendingRequest)
        #expect(coordinator.promptRequest == 1)
    }

    @Test("Back from Insights asks after 60 seconds in the app, so Apple Health alone is enough")
    func returnFromInsights() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        clock.now += 59
        coordinator.noteReturnFromInsights()
        #expect(!coordinator.hasPendingRequest)
        clock.now += 1
        coordinator.noteReturnFromInsights()
        #expect(coordinator.hasPendingRequest)
        #expect(coordinator.promptNow(moment: calm))
    }

    @Test("The 60 seconds start over after the background, not after an interruption")
    func sessionStart() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        clock.now += 45
        coordinator.noteAppActive()
        clock.now += 15
        coordinator.noteReturnFromInsights()
        #expect(coordinator.hasPendingRequest, "Control Center does not end the session")

        coordinator.noteAppInBackground()
        coordinator.noteAppActive()
        clock.now += 30
        coordinator.noteReturnFromInsights()
        #expect(!coordinator.hasPendingRequest)
    }

    // MARK: Ending a request

    @Test("The background ends a waiting request, and a value recorded there leaves none")
    func background() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(coordinator.hasPendingRequest)
        coordinator.noteAppInBackground()
        #expect(!coordinator.hasPendingRequest)
        // A clean value from the watch wakes the app in the background.
        coordinator.recordCapture(flagged: false, outcome: .success)
        coordinator.noteAppActive()
        #expect(!coordinator.hasPendingRequest, "nothing waits at the next opening")
        #expect(coordinator.state.lastPromptAt == nil)
    }

    @Test("A wait that gave up can ask again at the next occasion")
    func dropRequest() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: false, outcome: .success)
        coordinator.dropRequest()
        #expect(!coordinator.hasPendingRequest)
        #expect(coordinator.state.lastPromptAt == nil, "given up is not asked")
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(coordinator.hasPendingRequest)
    }

    @Test("A granted prompt is the last one, also two years later")
    func promptIsSpent() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: false, outcome: .success)
        var busy = calm
        busy.isSheetPresented = true
        #expect(!coordinator.promptNow(moment: busy))
        #expect(coordinator.state.lastPromptAt == nil, "a refused moment records nothing")
        #expect(coordinator.promptNow(moment: calm))
        #expect(!coordinator.hasPendingRequest)
        #expect(coordinator.state.lastPromptAt == clock.now)

        clock.now += 730 * Self.day
        coordinator.noteAppActive()
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(!coordinator.hasPendingRequest)
        #expect(!coordinator.promptNow(moment: calm))
    }

    @Test("TestFlight spends nothing")
    func nothingSpentInTestFlight() {
        let coordinator = makeDue(clock: Clock())
        coordinator.recordCapture(flagged: false, outcome: .success)
        var moment = calm
        moment.isTestFlight = true
        #expect(!coordinator.promptNow(moment: moment))
        #expect(coordinator.state.lastPromptAt == nil)
        #expect(coordinator.promptNow(moment: calm), "the store version may still ask")
    }

    @Test("Signing out ends a waiting request and keeps the days, the quiet period and the asked date")
    func signOut() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: false, outcome: .success)
        coordinator.resetForSignOut()
        #expect(!coordinator.hasPendingRequest)
        #expect(coordinator.state.usedDays == 14)
        #expect(coordinator.promptNow(moment: calm))
        coordinator.noteHardMoment()
        let before = coordinator.state
        coordinator.resetForSignOut()
        #expect(coordinator.state == before)
    }

    // MARK: Quiet

    @Test("A flagged value or a low mood keeps it quiet for 24 hours")
    func quietAfterFlagged() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: true, outcome: .success)
        expectQuiet(coordinator, clock: clock, for: Self.day)
    }

    @Test("A flagged value that is only queued keeps it quiet too")
    func quietAfterQueuedFlagged() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.recordCapture(flagged: true, outcome: .queued)
        expectQuiet(coordinator, clock: clock, for: Self.day)
    }

    @Test("A failed save keeps it quiet for 24 hours")
    func quietAfterFailedSave() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        note(75, on: coordinator, outcome: .failed(.unauthorized))
        expectQuiet(coordinator, clock: clock, for: Self.day)
    }

    @Test("A save that ended with its session is no failed save")
    func canceledSave() {
        let coordinator = makeDue(clock: Clock())
        note(75, on: coordinator, outcome: .failed(.canceled))
        #expect(coordinator.state.quietUntil == nil)
        #expect(!coordinator.hasPendingRequest)
    }

    @Test("A hard moment keeps it quiet for seven days, and a flagged value does not shorten that")
    func quietAfterHardMoment() {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        coordinator.noteHardMoment()
        let end = coordinator.state.quietUntil
        coordinator.recordCapture(flagged: true, outcome: .success)
        #expect(coordinator.state.quietUntil == end)
        expectQuiet(coordinator, clock: clock, for: 7 * Self.day)
    }

    @Test("A quiet period that begins during the wait refuses the prompt")
    func quietDuringWait() {
        let coordinator = makeDue(clock: Clock())
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(coordinator.hasPendingRequest)
        coordinator.noteHardMoment()
        #expect(!coordinator.promptNow(moment: calm))
        #expect(coordinator.state.lastPromptAt == nil)
    }

    /// No request right before the end of the quiet period, one at its end.
    private func expectQuiet(
        _ coordinator: ReviewPromptCoordinator,
        clock: Clock,
        for duration: TimeInterval,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let start = clock.now
        clock.now = start + duration - 1
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(!coordinator.hasPendingRequest, sourceLocation: sourceLocation)
        #expect(!coordinator.promptNow(moment: calm), sourceLocation: sourceLocation)
        clock.now = start + duration
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(coordinator.hasPendingRequest, sourceLocation: sourceLocation)
        #expect(coordinator.promptNow(moment: calm), sourceLocation: sourceLocation)
    }
}

// MARK: - Values against the ranges, and the update

extension ReviewPromptCoordinatorTests {
    @Test("A value without known ranges and a kind without a range are both uneasy")
    func uncheckedValues() async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        note(80, on: coordinator)
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day)
        clock.now += 2 * Self.day
        coordinator.noteMeasurement(kind: .bodyTemperature, value: .scalar(39.4), glucoseContext: nil, outcome: .success)
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day)
        #expect(!coordinator.hasPendingRequest)
    }

    @Test("While the ranges load it is already quiet; a passed check takes that back and asks")
    func markTakenBack() async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        let ranges = FakeRanges(loaded: false)
        coordinator.ranges = ranges
        note(75, on: coordinator)
        #expect(coordinator.state.quietUntil == clock.now + Self.day, "quiet before the load")
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day, "still quiet during the load")
        ranges.finishLoad()
        await settle()
        #expect(coordinator.state.quietUntil == nil)
        #expect(coordinator.hasPendingRequest)
    }

    @Test("A value out of range keeps the quiet period after the load")
    func markStands() async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        let ranges = FakeRanges(loaded: false)
        coordinator.ranges = ranges
        note(120, on: coordinator)
        await settle()
        ranges.finishLoad()
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day)
        #expect(!coordinator.hasPendingRequest)
    }

    @Test("Two clean values checked at once leave no quiet period behind")
    func twoChecksPass() async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        let ranges = FakeRanges(loaded: false)
        coordinator.ranges = ranges
        note(75, on: coordinator)
        clock.now += 1
        note(76, on: coordinator)
        await settle()
        ranges.finishLoad()
        await settle()
        #expect(coordinator.state.quietUntil == nil)
        #expect(coordinator.hasPendingRequest)
    }

    @Test("Of two values checked at once, one out of range is enough, whichever came first", arguments: [
        [120.0, 75.0], [75.0, 120.0]
    ])
    func twoChecksOneFlagged(_ values: [Double]) async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        let ranges = FakeRanges(loaded: false)
        coordinator.ranges = ranges
        for value in values {
            clock.now += 1
            note(value, on: coordinator)
        }
        await settle()
        ranges.finishLoad()
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day)
        #expect(!coordinator.hasPendingRequest)
    }

    @Test("Ranges that did not load leave the value uneasy, and the next check starts afresh")
    func failedLoad() async {
        let clock = Clock()
        let coordinator = makeDue(clock: clock)
        let ranges = FakeRanges(loaded: false)
        coordinator.ranges = ranges
        note(75, on: coordinator)
        await settle()
        ranges.finishLoad(succeeds: false)
        await settle()
        #expect(coordinator.state.quietUntil == clock.now + Self.day)

        clock.now += 2 * Self.day
        note(75, on: coordinator)
        await settle()
        ranges.finishLoad()
        await settle()
        #expect(coordinator.hasPendingRequest)
        #expect(coordinator.promptNow(moment: calm))
    }

    @Test("A passed check takes back only its own mark, not a hard moment")
    func markLeavesHardMoment() async {
        for hardFirst in [true, false] {
            let clock = Clock()
            let coordinator = makeDue(clock: clock)
            let ranges = FakeRanges(loaded: false)
            coordinator.ranges = ranges
            if hardFirst { coordinator.noteHardMoment() }
            note(75, on: coordinator)
            await settle()
            if !hardFirst { coordinator.noteHardMoment() }
            ranges.finishLoad()
            await settle()
            #expect(coordinator.state.quietUntil == clock.now + 7 * Self.day)
            #expect(!coordinator.hasPendingRequest)
        }
    }

    // MARK: Update

    @Test("On an installation asked by 1.7.3 the new version never asks again")
    func updatePath() {
        let clock = Clock()
        let defaults = makeDefaults()
        let stored = """
        {"firstSeenAt":800000000,"capturedValues":14,"tenthValueUsed":true,"streakDays":0,\
        "lastPromptAt":820200000,"promptedVersion":"1.7.3"}
        """
        defaults.set(Data(stored.utf8), forKey: "dev.healthlog.reviewPrompt.state")
        let coordinator = makeCoordinator(clock: clock, defaults: defaults)
        for _ in 0 ..< 30 {
            clock.now += Self.day
            coordinator.noteAppActive()
            coordinator.noteHardMoment()
        }
        clock.now += 300 * Self.day
        coordinator.recordCapture(flagged: false, outcome: .success)
        #expect(!coordinator.hasPendingRequest)
        #expect(!coordinator.promptNow(moment: calm))
        let reread = ReviewPromptStateStore(defaults: defaults).read()
        #expect(reread.lastPromptAt == Date(timeIntervalSinceReferenceDate: 820_200_000), "kept through every write")
    }
}
