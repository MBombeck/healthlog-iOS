import Foundation

/// What the review prompt remembers between launches: a count, a day and two
/// dates. Never a health value and never why it stays quiet.
///
/// Every field is optional on purpose. The synthesized decoder requires any
/// other field to be present, and a state it cannot read comes back empty,
/// which would ask somebody a second time. The counters 1.7.3 and earlier
/// wrote are ignored; their `lastPromptAt` is kept.
struct ReviewPromptState: Codable, Equatable {
    /// Distinct calendar days on which the app was open, counted up to
    /// ``ReviewPromptPolicy/usedDaysNeeded``.
    var usedDays: Int?
    /// The last day counted, `yyyy-MM-dd`.
    var lastUsedDay: String?
    /// No prompt before this instant.
    var quietUntil: Date?
    /// Set once. From then on nobody is asked again on this installation.
    var lastPromptAt: Date?
}

/// Where the user is when a prompt could appear. The defaults describe a
/// moment that is not calm, so a caller that forgets a field never opens one.
struct ReviewPromptMoment: Equatable {
    /// The app's scene is in the foreground and active; a dialog requested
    /// from the background or an inactive app is dropped by the system.
    var isForegroundActive = false
    var isDemo = false
    var isOffline = false
    var hasError = false
    var isInOnboarding = false
    var isInCoach = false
    var isSheetPresented = false
    /// A banner or toast sits over the tab, such as the undo pill.
    var hasOverlay = false
    var isAtTabRoot = false
    /// A dose is due or was missed, or today's doses are not known yet.
    var hasDueDose = false
    /// An illness that is not chronic is open, or the list could not be read.
    var hasOpenIllness = false
    /// The system shows no dialog in TestFlight, so the question would be
    /// spent on nothing.
    var isTestFlight = false

    /// Nothing on screen that a system dialog would interrupt, and nothing
    /// known that makes this a bad time.
    var isCalm: Bool {
        isForegroundActive && isAtTabRoot && !isDemo && !isOffline && !hasError && !isInOnboarding && !isInCoach
            && !isSheetPresented && !hasOverlay && !hasDueDose && !hasOpenIllness && !isTestFlight
    }
}

/// What is looked up once per wait, right before the dialog. `nil` means the
/// answer could not be had, which counts against asking.
struct ReviewPromptLastCheck: Equatable {
    var hasOpenIllness: Bool?
    var isTestFlight: Bool?

    var allowsPrompt: Bool {
        hasOpenIllness == false && isTestFlight == false
    }
}

/// What the shell can observe about the screen right now, before it is read
/// as a ``ReviewPromptMoment``. Plain values, so the reading is testable
/// without a window.
struct ReviewPromptObservation: Equatable {
    /// An active foreground scene with a key window exists.
    var hasActiveScene = false
    /// SwiftUI reports the scene phase as active.
    var scenePhaseIsActive = false
    /// Something is presented over the root controller.
    var hasPresentation = false
    /// The router's answer for the selected tab, `nil` when it keeps no path.
    var routerSaysRoot: Bool?
    /// The selected tab's navigation stack depth, `nil` when none was found.
    var stackIsAtRoot: Bool?
    var interfaceUp = false
    var serverAnswers = false
    var isDemo = false
    var hasOverlay = false
    /// `nil` while today's dose list is not there.
    var hasDueDose: Bool?
    /// `nil` until it was looked up in this wait.
    var lastCheck: ReviewPromptLastCheck?

    var moment: ReviewPromptMoment {
        ReviewPromptMoment(
            isForegroundActive: hasActiveScene && scenePhaseIsActive,
            isDemo: isDemo,
            isOffline: !interfaceUp,
            hasError: interfaceUp && !serverAnswers,
            // The shell only exists after onboarding, and the coach is a sheet,
            // which the presentation check rules out.
            isInOnboarding: false,
            isInCoach: false,
            isSheetPresented: hasPresentation,
            hasOverlay: hasOverlay,
            isAtTabRoot: isAtTabRoot,
            hasDueDose: hasDueDose != false,
            hasOpenIllness: lastCheck.map { $0.hasOpenIllness != false } ?? false,
            isTestFlight: lastCheck.map { $0.isTestFlight != false } ?? false
        )
    }

    /// Pages opened with `navigationDestination(isPresented:)` or `(item:)`
    /// never enter the router's path, so its "at the root" holds only while
    /// the measured stack does not disagree. Without a stack (the iPad's
    /// sidebar) the router decides, without a path the stack.
    private var isAtTabRoot: Bool {
        (routerSaysRoot ?? stackIsAtRoot ?? false) && stackIsAtRoot != false
    }
}

/// One step of the shell's wait for a calm moment.
enum ReviewPromptWaitStep: Equatable {
    /// Calm now and at the previous look: make the last check, then look again.
    case check
    /// Calm now and at the previous look, and the last check passed.
    case prompt
    /// Something that does not pass within this wait: end the request.
    case giveUp
    /// The app is not active: stop. Coming back from an interruption looks
    /// again; the background ends the request.
    case suspend
    /// Look again; `calm` is what this look saw.
    case wait(calm: Bool)
}

/// **When the App Store review prompt may appear.**
///
/// Once per installation, after 14 days on which the app was open, in a calm
/// moment, and then never again. It does not ask whether somebody likes the
/// app or did well with it; the quiet periods only move the moment.
enum ReviewPromptPolicy {
    static let usedDaysNeeded = 14
    /// How long the app has to be open before going from Insights back to
    /// Home counts as an occasion.
    static let openBeforeReturn: TimeInterval = 60
    /// After a value out of range or not checkable, a low mood, or a save
    /// that failed.
    static let quietAfterUneasyCapture: TimeInterval = 24 * 60 * 60
    /// After a crisis card, a wellbeing questionnaire, or a seizure.
    static let quietAfterHardMoment: TimeInterval = 7 * 24 * 60 * 60

    /// The app was open on `dayKey`. A day counts once; gaps do no harm.
    static func opened(_ state: ReviewPromptState, dayKey: String) -> ReviewPromptState {
        guard state.lastPromptAt == nil, state.lastUsedDay != dayKey else { return state }
        var next = state
        next.lastUsedDay = dayKey
        next.usedDays = min((state.usedDays ?? 0) + 1, usedDaysNeeded)
        return next
    }

    /// Stays quiet until `date`. Never shortens a longer quiet period.
    static func quiet(_ state: ReviewPromptState, until date: Date) -> ReviewPromptState {
        var next = state
        next.quietUntil = max(state.quietUntil ?? .distantPast, date)
        return next
    }

    /// Whether looking for a calm moment is worth it at all.
    static func isDue(_ state: ReviewPromptState, now: Date) -> Bool {
        state.lastPromptAt == nil
            && (state.usedDays ?? 0) >= usedDaysNeeded
            && (state.quietUntil ?? .distantPast) <= now
    }

    static func mayAsk(_ state: ReviewPromptState, moment: ReviewPromptMoment, now: Date) -> Bool {
        isDue(state, now: now) && moment.isCalm
    }

    /// The question is spent, for good.
    static func asked(_ state: ReviewPromptState, now: Date) -> ReviewPromptState {
        var next = state
        next.lastPromptAt = now
        return next
    }

    /// The shell's next step for what it just looked at.
    static func waitStep(_ observation: ReviewPromptObservation, wasCalm: Bool) -> ReviewPromptWaitStep {
        let moment = observation.moment
        guard moment.isForegroundActive else { return .suspend }
        // Waiting for the dose would put the dialog right behind its confirmation.
        if observation.hasDueDose == true { return .giveUp }
        if let check = observation.lastCheck, !check.allowsPrompt { return .giveUp }
        guard moment.isCalm, wasCalm else { return .wait(calm: moment.isCalm) }
        return observation.lastCheck == nil ? .check : .prompt
    }
}
