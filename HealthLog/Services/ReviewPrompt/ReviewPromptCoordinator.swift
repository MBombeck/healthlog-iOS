import Foundation
import Observation

/// Persists ``ReviewPromptState`` in `UserDefaults`.
struct ReviewPromptStateStore {
    static let key = "dev.healthlog.reviewPrompt.state"

    let defaults: UserDefaults

    func read() -> ReviewPromptState {
        guard let data = defaults.data(forKey: Self.key),
              let state = try? JSONDecoder().decode(ReviewPromptState.self, from: data) else { return ReviewPromptState() }
        return state
    }

    func write(_ state: ReviewPromptState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

/// The user's ranges, as the review prompt needs them.
@MainActor
protocol ReviewPromptRangeSource: AnyObject {
    var hasLoadedRanges: Bool { get }
    func loadRanges() async
    func band(for metric: ThresholdMetric) -> ThresholdRange?
}

extension UserThresholdsStore: ReviewPromptRangeSource {
    var hasLoadedRanges: Bool {
        lastLoadedAt != nil
    }

    func loadRanges() async {
        await load()
    }
}

/// **Feeds the review-prompt policy and tells the shell when to look.**
///
/// The shell reports when the app is opened and left, the stores report
/// recorded values and hard moments. After a clean, server-confirmed value or
/// a return from Insights the coordinator raises ``hasPendingRequest`` (and
/// bumps ``promptRequest``) if the question is due. The shell then waits until
/// the user is back on a tab root of the active app and asks
/// ``promptNow(moment:)`` before showing the system dialog.
@MainActor
@Observable
final class ReviewPromptCoordinator {
    static let live = ReviewPromptCoordinator(store: ReviewPromptStateStore(defaults: .standard))

    /// Bumped with every new request, so the shell's wait restarts.
    private(set) var promptRequest = 0
    /// A request is waiting for a calm moment. It ends when the dialog is
    /// shown, when the wait gives it up, when the app goes to the background,
    /// and on sign-out.
    private(set) var hasPendingRequest = false

    @ObservationIgnored private let store: ReviewPromptStateStore
    @ObservationIgnored private let clock: () -> Date
    /// Since when the app is open, `nil` in the background.
    @ObservationIgnored private var openSince: Date?
    /// Measurements whose ranges are still loading.
    @ObservationIgnored private var openChecks: OpenChecks?
    /// The container whose stores report here, so a rebuilt container is
    /// wired once more and the same one never twice.
    @ObservationIgnored var wiredContainer: ObjectIdentifier?
    /// The user's ranges, which a recorded measurement is checked against.
    @ObservationIgnored weak var ranges: (any ReviewPromptRangeSource)?

    init(store: ReviewPromptStateStore, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.clock = clock
    }

    var state: ReviewPromptState {
        store.read()
    }

    // MARK: - Opening and leaving

    /// The app is in front. Counts the calendar day, on the device's calendar.
    func noteAppActive() {
        let now = clock()
        if openSince == nil { openSince = now }
        let before = store.read()
        let next = ReviewPromptPolicy.opened(before, dayKey: MedicationDayKey.string(for: now, timeZone: .current))
        if next != before { store.write(next) }
    }

    /// The app went to the background. A request still waiting ends here, so
    /// nothing appears right after the next opening.
    func noteAppInBackground() {
        openSince = nil
        hasPendingRequest = false
    }

    /// Back on Home from Insights: the occasion for everyone whose values
    /// come from Apple Health and who never records one by hand.
    func noteReturnFromInsights() {
        guard let openSince, clock().timeIntervalSince(openSince) >= ReviewPromptPolicy.openBeforeReturn else { return }
        requestIfDue()
    }

    // MARK: - Recorded values

    /// A measurement or mood was recorded. Only a clean one the server
    /// confirmed asks for a prompt. A failed save is not a calm moment; a
    /// write that ended because the session did says nothing.
    func recordCapture(flagged: Bool, outcome: MedicationsStore.WriteOutcome) {
        switch outcome {
        case .failed(.canceled):
            return
        case .failed:
            stayQuiet(for: ReviewPromptPolicy.quietAfterUneasyCapture)
        case .queued, .success:
            if flagged {
                stayQuiet(for: ReviewPromptPolicy.quietAfterUneasyCapture)
            } else if outcome == .success {
                requestIfDue()
            }
        }
    }

    /// A measurement left the measure sheet or the watch. When the ranges
    /// still have to load, the quiet period starts at once and is taken back
    /// only once the check passed, so a wait that is already running never
    /// sees an unchecked value as calm.
    func noteMeasurement(
        kind: MetricKind,
        value: MeasurementValue,
        glucoseContext: GlucoseContext?,
        outcome: MedicationsStore.WriteOutcome
    ) {
        guard outcome.didLand else { return recordCapture(flagged: false, outcome: outcome) }
        let measurement = Measurement(
            id: "review-check",
            kind: kind,
            recordedAt: clock(),
            value: value,
            glucoseContext: glucoseContext
        )
        let needsRanges = beginCheck(measurement)
        Task { await finishCheck(measurement, outcome: outcome, needsRanges: needsRanges) }
    }

    // MARK: - Hard moments

    /// A crisis card was shown, a wellbeing questionnaire was completed or a
    /// seizure was logged. Only the end of the quiet period is kept, never
    /// which of them it was.
    func noteHardMoment() {
        stayQuiet(for: ReviewPromptPolicy.quietAfterHardMoment)
    }

    // MARK: - Asking

    /// `true` when the dialog is to be shown now; the question is then spent.
    func promptNow(moment: ReviewPromptMoment) -> Bool {
        let now = clock()
        let current = store.read()
        guard ReviewPromptPolicy.mayAsk(current, moment: moment, now: now) else { return false }
        store.write(ReviewPromptPolicy.asked(current, now: now))
        hasPendingRequest = false
        return true
    }

    /// The wait gave up; the next occasion asks again.
    func dropRequest() {
        hasPendingRequest = false
    }

    /// Sign-out: a request still waiting must not fire for the next account.
    /// What is stored belongs to the installation and stays.
    func resetForSignOut() {
        openChecks = nil
        hasPendingRequest = false
    }

    /// Only while the app is open: a value from the watch that wakes the app
    /// in the background must not leave a request for the next opening.
    private func requestIfDue() {
        guard openSince != nil, ReviewPromptPolicy.isDue(store.read(), now: clock()) else { return }
        hasPendingRequest = true
        promptRequest += 1
    }

    private func stayQuiet(for duration: TimeInterval) {
        // A real reason to be quiet: no check may take this back.
        openChecks = nil
        store.write(ReviewPromptPolicy.quiet(store.read(), until: clock().addingTimeInterval(duration)))
    }

    // MARK: - Checks still running

    private struct OpenChecks {
        /// The quiet period from before the first of them.
        let before: Date?
        /// The one they set.
        var mark: Date
        var running: Int
    }

    private func beginCheck(_ measurement: Measurement) -> Bool {
        guard let ranges, !ranges.hasLoadedRanges,
              ReviewPromptCaptureCheck.rangeChecks(for: measurement) != nil else { return false }
        let current = store.read()
        let mark = clock().addingTimeInterval(ReviewPromptPolicy.quietAfterUneasyCapture)
        if var checks = openChecks {
            checks.mark = mark
            checks.running += 1
            openChecks = checks
        } else {
            openChecks = OpenChecks(before: current.quietUntil, mark: mark, running: 1)
        }
        store.write(ReviewPromptPolicy.quiet(current, until: mark))
        return true
    }

    private func finishCheck(_ measurement: Measurement, outcome: MedicationsStore.WriteOutcome, needsRanges: Bool) async {
        if needsRanges { await ranges?.loadRanges() }
        let flagged = ReviewPromptCaptureCheck.isFlagged(measurement) { [ranges] in ranges?.band(for: $0) }
        if needsRanges, !flagged { checkPassed() }
        recordCapture(flagged: flagged, outcome: outcome)
    }

    /// The last check that passes takes the mark back, and only the mark: a
    /// longer quiet period stands.
    private func checkPassed() {
        guard var checks = openChecks else { return }
        checks.running -= 1
        guard checks.running == 0 else {
            openChecks = checks
            return
        }
        openChecks = nil
        var current = store.read()
        guard current.quietUntil == checks.mark else { return }
        current.quietUntil = checks.before
        store.write(current)
    }
}
