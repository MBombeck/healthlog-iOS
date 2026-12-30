import Foundation

/// **Which overlays the fixture world answers with.**
///
/// The fixture tables (`HermeticFixtures*.swift`) are one invented account,
/// layered: a shared table plus opt-in overlays (the sweep's readings, the
/// scores, the start page, the Coach, ...). Each overlay asks this type
/// whether it is switched on.
///
/// Two callers switch overlays, and only these two:
///
/// - **The demonstration mode** (``DemoMode``, Release and Debug): a fixed,
///   compiled-in list (``demoArguments``). Nothing from outside the app can
///   add to it.
/// - **UI tests** (Debug only): the process's launch arguments. A Release
///   build never reads them, so no launch argument can switch an overlay on
///   in a build that reaches a customer.
///
/// While the demonstration runs, its list wins over the launch arguments, so a
/// Debug run of the demo answers exactly what a Release run answers.
enum FixtureSwitches {
    /// The overlays of the demonstration account: the store pictures' world.
    /// One year of readings, medications with doses, the six scores, the start
    /// page with rings and tiles, the Coach with sources.
    static let demoArguments: [String] = [
        "-uitest-phase8", "insightsAccessibility",
        "-uitest-marketing",
        "-uitest-sweep",
        "-uitest-scores",
        "-uitest-home-d",
        "-uitest-tilerow",
        "-uitest-tilerow-store",
        "-uitest-coach-r",
        "-uitest-citations",
        "-uitest-scores-v2",
        "-uitest-imaging",
        "-uitest-visits",
        "-uitest-vaccinations",
        "-uitest-workouts150",
        "-uitest-timeline",
        "-uitest-sleep-rating"
    ]

    /// The switches in force for this request.
    static var arguments: [String] {
        if DemoMode.isActive { return demoArguments }
        #if DEBUG
            return ProcessInfo.processInfo.arguments
        #else
            return []
        #endif
    }

    /// `-uitest-fail <part>`: every route whose path holds `<part>` answers
    /// 500, so the failed state of a block can be photographed.
    static func fails(_ path: String) -> Bool {
        let arguments = arguments
        guard let index = arguments.firstIndex(of: "-uitest-fail"), arguments.indices.contains(index + 1) else { return false }
        return path.contains(arguments[index + 1])
    }

    /// The scenario vocabulary of the Phase-8 fixtures, passed as
    /// `-uitest-phase8 <rawValue>`. A scenario only ever changes what the
    /// *fixtures* answer.
    ///
    /// Each case is owned by exactly one test, so a scenario can never drift
    /// into meaning two things at once.
    enum Phase8Scenario: String, CaseIterable, Sendable {
        /// The authenticated shell on the default fixtures — the release
        /// surfaces (medication, About, support, logout, audit).
        case releaseSurface
        /// A document list whose newest filter answers slowly, so a stale
        /// result has a window in which it can still be on screen.
        case documentsDelayedFilter
        /// A bulk action the server half-refuses.
        case documentsPartialBulk
        /// Every `/api/documents/inbound*` route answers `403
        /// module.disabled` while the module gate still reads enabled.
        case documentsModuleDisabled
        /// An unauthenticated boot whose `/api/auth/me` says the tour is
        /// already complete — the returning user who should not be re-asked.
        case returningLoginCompleted
        /// The same boot for an account whose setup is genuinely
        /// outstanding: `/api/auth/me` answers `onboardingTourCompleted:
        /// false`, so the optional tail is reached truthfully rather than by
        /// the flow ignoring the answer.
        case returningLoginIncomplete
        /// The optional profile step, with its write refused server-side.
        case onboardingProfileFailure
        /// The authenticated shell with four renderable wellness scores on the
        /// derived batch route, so the Insights score grid has something to
        /// lay out.
        case insightsAccessibility
    }

    static let phase8Argument = "-uitest-phase8"

    /// The active Phase-8 scenario, or `nil`.
    static var phase8Scenario: Phase8Scenario? {
        let arguments = arguments
        guard let index = arguments.firstIndex(of: phase8Argument),
              arguments.index(after: index) < arguments.endIndex else { return nil }
        return Phase8Scenario(rawValue: arguments[arguments.index(after: index)])
    }

    /// The marketing overlay: medications with doses, a compliance card, an
    /// empty greeting salutation. Every other route falls through unchanged.
    static let marketingOverlayArgument = "-uitest-marketing"

    static var isMarketingOverlayActive: Bool {
        arguments.contains(marketingOverlayArgument)
    }

    /// The two web-handoff routes, served only for `WebLoginJourneyUITest`
    /// (see `HermeticUITestSupport.webLoginRoutesArgument`).
    static let webLoginRoutesArgument = "-uitest-weblogin"

    static var servesWebLoginRoutes: Bool {
        arguments.contains(webLoginRoutesArgument)
    }

    /// The fixture account's identity. The fixtures reference the same id.
    static let seededUserID = "hermetic-user"
}
