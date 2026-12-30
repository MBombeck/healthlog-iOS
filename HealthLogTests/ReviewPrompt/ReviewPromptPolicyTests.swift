import Foundation
@testable import HealthLog
import Testing

/// Pins when the App Store review prompt may appear: once per installation,
/// after 14 days of use, in a calm moment.
@Suite("Review prompt policy")
struct ReviewPromptPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    /// Active app, on a tab root, nothing in the way.
    private let calm = ReviewPromptMoment(isForegroundActive: true, isAtTabRoot: true)
    private let day: TimeInterval = 24 * 60 * 60

    private func days(_ count: Double) -> Date {
        start.addingTimeInterval(count * day)
    }

    private func used(_ count: Int, every step: Int = 1) -> ReviewPromptState {
        var state = ReviewPromptState()
        for index in 0 ..< count {
            state = ReviewPromptPolicy.opened(state, dayKey: "day-\(index * step)")
        }
        return state
    }

    private func mayAsk(_ state: ReviewPromptState, at now: Date) -> Bool {
        ReviewPromptPolicy.mayAsk(state, moment: calm, now: now)
    }

    // MARK: Days of use

    @Test("Thirteen days of use are not enough, fourteen are")
    func fourteenDays() {
        #expect(!mayAsk(used(13), at: start))
        #expect(mayAsk(used(14), at: start))
    }

    @Test("The same day counts once, however often the app is opened")
    func sameDayOnce() {
        var state = used(13)
        for _ in 0 ..< 20 {
            state = ReviewPromptPolicy.opened(state, dayKey: "day-12")
        }
        #expect(state.usedDays == 13)
        #expect(!mayAsk(state, at: start))
    }

    @Test("Gaps between the days do no harm")
    func gaps() {
        #expect(mayAsk(used(14, every: 9), at: start))
    }

    @Test("Nobody is asked on a fresh state")
    func freshState() {
        #expect(!mayAsk(ReviewPromptState(), at: start))
    }

    // MARK: Once

    @Test("Asked once means never again, whatever happens later")
    func onlyOnce() {
        var state = ReviewPromptPolicy.asked(used(14), now: start)
        #expect(!mayAsk(state, at: start))
        for index in 100 ..< 200 {
            state = ReviewPromptPolicy.opened(state, dayKey: "day-\(index)")
        }
        #expect(!mayAsk(state, at: days(2 * 365)))
        #expect(state.lastPromptAt == start)
    }

    // MARK: Quiet

    @Test("Quiet until the instant given, not longer")
    func quietEnds() {
        let state = ReviewPromptPolicy.quiet(used(14), until: days(1))
        #expect(!mayAsk(state, at: days(0.999)))
        #expect(mayAsk(state, at: days(1)))
    }

    @Test("A shorter quiet period never shortens a longer one")
    func quietNeverShortens() {
        var state = ReviewPromptPolicy.quiet(used(14), until: days(7))
        state = ReviewPromptPolicy.quiet(state, until: days(1))
        #expect(state.quietUntil == days(7))
        #expect(!mayAsk(state, at: days(6.9)))
    }

    @Test("A day after an uneasy value, a week after a hard moment")
    func quietLengths() {
        #expect(ReviewPromptPolicy.quietAfterUneasyCapture == day)
        #expect(ReviewPromptPolicy.quietAfterHardMoment == 7 * day)
        #expect(ReviewPromptPolicy.openBeforeReturn == 60)
    }

    // MARK: Moment

    @Test("Each unsettled moment blocks the prompt", arguments: [
        \ReviewPromptMoment.isDemo, \.isOffline, \.hasError, \.isInOnboarding, \.isInCoach, \.isSheetPresented,
        \.hasOverlay, \.hasDueDose, \.hasOpenIllness, \.isTestFlight
    ] as [WritableKeyPath<ReviewPromptMoment, Bool> & Sendable])
    func momentBlocks(_ field: WritableKeyPath<ReviewPromptMoment, Bool> & Sendable) {
        #expect(calm.isCalm)
        var moment = calm
        moment[keyPath: field] = true
        #expect(!moment.isCalm)
        #expect(!ReviewPromptPolicy.mayAsk(used(14), moment: moment, now: start))
    }

    @Test("In the background and away from a tab root the moment is not calm")
    func neededFields() {
        #expect(!ReviewPromptMoment(isForegroundActive: false, isAtTabRoot: true).isCalm)
        #expect(!ReviewPromptMoment(isForegroundActive: true, isAtTabRoot: false).isCalm)
        #expect(!ReviewPromptMoment().isCalm)
    }

    // MARK: Observation

    private var settled: ReviewPromptObservation {
        ReviewPromptObservation(
            hasActiveScene: true,
            scenePhaseIsActive: true,
            routerSaysRoot: true,
            interfaceUp: true,
            serverAnswers: true,
            hasDueDose: false
        )
    }

    private var checked: ReviewPromptObservation {
        var observation = settled
        observation.lastCheck = ReviewPromptLastCheck(hasOpenIllness: false, isTestFlight: false)
        return observation
    }

    @Test("Without an active foreground scene the moment is not calm")
    func noActiveScene() {
        #expect(settled.moment.isCalm)
        var noScene = settled
        noScene.hasActiveScene = false
        #expect(!noScene.moment.isForegroundActive)
        var inactive = settled
        inactive.scenePhaseIsActive = false
        #expect(!inactive.moment.isCalm)
    }

    @Test("Presentation, banners, offline, and an unanswered server each keep it unsettled")
    func observationBlocks() {
        var presented = settled
        presented.hasPresentation = true
        #expect(presented.moment.isSheetPresented && !presented.moment.isCalm)
        var overlay = settled
        overlay.hasOverlay = true
        #expect(!overlay.moment.isCalm)
        var offline = settled
        offline.interfaceUp = false
        #expect(offline.moment.isOffline && !offline.moment.hasError)
        var silent = settled
        silent.serverAnswers = false
        #expect(silent.moment.hasError && !silent.moment.isOffline)
        var demo = settled
        demo.isDemo = true
        #expect(!demo.moment.isCalm)
    }

    @Test("The router says root and the stack does not disagree; without a stack the router decides, without a path the stack")
    func rootSources() {
        func isRoot(router: Bool?, stack: Bool?) -> Bool {
            var observation = settled
            observation.routerSaysRoot = router
            observation.stackIsAtRoot = stack
            return observation.moment.isAtTabRoot
        }
        #expect(isRoot(router: true, stack: true))
        #expect(isRoot(router: true, stack: nil))
        #expect(isRoot(router: nil, stack: true))
        // The symptom entry on Home: not in the router's path.
        #expect(!isRoot(router: true, stack: false))
        #expect(!isRoot(router: false, stack: true))
        #expect(!isRoot(router: false, stack: nil))
        #expect(!isRoot(router: nil, stack: false))
        #expect(!isRoot(router: nil, stack: nil))
    }

    // MARK: Waiting

    @Test("The wait suspends outside the active app and needs two calm looks in a row")
    func waitSteps() {
        var inactive = checked
        inactive.scenePhaseIsActive = false
        #expect(ReviewPromptPolicy.waitStep(inactive, wasCalm: true) == .suspend)
        #expect(ReviewPromptPolicy.waitStep(checked, wasCalm: false) == .wait(calm: true))
        #expect(ReviewPromptPolicy.waitStep(checked, wasCalm: true) == .prompt)
        var busy = checked
        busy.hasPresentation = true
        #expect(ReviewPromptPolicy.waitStep(busy, wasCalm: true) == .wait(calm: false))
    }

    @Test("Without the last check there is no prompt, only the check")
    func lastCheckComesFirst() {
        #expect(ReviewPromptPolicy.waitStep(settled, wasCalm: false) == .wait(calm: true))
        #expect(ReviewPromptPolicy.waitStep(settled, wasCalm: true) == .check)
    }

    @Test("A due dose ends the wait instead of putting the dialog behind its confirmation")
    func dueDose() {
        var due = checked
        due.hasDueDose = true
        #expect(!due.moment.isCalm)
        #expect(ReviewPromptPolicy.waitStep(due, wasCalm: true) == .giveUp)
    }

    @Test("While today's doses are not known the wait goes on, but never asks")
    func unknownDoses() {
        var unknown = checked
        unknown.hasDueDose = nil
        #expect(ReviewPromptPolicy.waitStep(unknown, wasCalm: true) == .wait(calm: false))
    }

    @Test("An open illness ends the wait, and so does a list that cannot be read")
    func openIllness() {
        for answer in [true, nil] as [Bool?] {
            var observation = settled
            observation.lastCheck = ReviewPromptLastCheck(hasOpenIllness: answer, isTestFlight: false)
            #expect(observation.moment.hasOpenIllness)
            #expect(ReviewPromptPolicy.waitStep(observation, wasCalm: true) == .giveUp)
        }
    }

    @Test("TestFlight ends the wait, and so does a StoreKit that does not say")
    func copyFromTestFlight() {
        for answer in [true, nil] as [Bool?] {
            var observation = settled
            observation.lastCheck = ReviewPromptLastCheck(hasOpenIllness: false, isTestFlight: answer)
            #expect(observation.moment.isTestFlight)
            #expect(ReviewPromptPolicy.waitStep(observation, wasCalm: true) == .giveUp)
        }
    }

    // MARK: Stored state

    /// What 1.7.3 wrote, dates as reference-date seconds.
    private func stored173(prompted: Bool) -> Data {
        let prompt = prompted ? #","lastPromptAt":820200000,"promptedVersion":"1.7.3""# : ""
        return Data("""
        {"firstSeenAt":800000000,"capturedValues":14,"tenthValueUsed":\(prompted),"streakDays":5,\
        "lastAdherentDay":"2026-12-28","lastFlaggedCaptureAt":820100000\(prompt)}
        """.utf8)
    }

    @Test("A state from 1.7.3 that was asked stays asked")
    func updateKeepsAsked() throws {
        var state = try JSONDecoder().decode(ReviewPromptState.self, from: stored173(prompted: true))
        #expect(state.lastPromptAt == Date(timeIntervalSinceReferenceDate: 820_200_000))
        for index in 0 ..< 30 {
            state = ReviewPromptPolicy.opened(state, dayKey: "day-\(index)")
        }
        #expect(!mayAsk(state, at: Date(timeIntervalSinceReferenceDate: 900_000_000)))
    }

    @Test("A state from 1.7.3 that was not asked starts at zero days")
    func updateStartsAtZero() throws {
        var state = try JSONDecoder().decode(ReviewPromptState.self, from: stored173(prompted: false))
        #expect(state == ReviewPromptState())
        let now = Date(timeIntervalSinceReferenceDate: 820_300_000)
        #expect(!mayAsk(state, at: now), "nobody is asked right after the update")
        for index in 0 ..< 14 {
            #expect(!mayAsk(state, at: now))
            state = ReviewPromptPolicy.opened(state, dayKey: "day-\(index)")
        }
        #expect(mayAsk(state, at: now))
    }

    @Test("The stored state holds a count, a day and two dates only")
    func stateShape() throws {
        let full = ReviewPromptPolicy.asked(ReviewPromptPolicy.quiet(used(14), until: days(1)), now: start)
        let data = try JSONEncoder().encode(full)
        let keys = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys
        #expect(Set(keys) == ["usedDays", "lastUsedDay", "quietUntil", "lastPromptAt"])
        #expect(try JSONDecoder().decode(ReviewPromptState.self, from: data) == full)
    }
}
