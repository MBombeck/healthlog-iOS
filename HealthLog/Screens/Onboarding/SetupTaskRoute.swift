import Foundation

/// **Where a row of the setup card leads.** Pure, so the map is testable
/// without a router; ``SetupTaskPerformer`` performs it. The web opens the
/// page where the task is done (`PERSON_TASK_ROWS`); the app opens its own
/// page for the same job.
enum SetupTaskRoute: Equatable, Sendable {
    /// "Continue setting up": the setup flow at the server's current step.
    case resumeFlow
    /// The flow's current step has no native screen: the server's web flow.
    case web(path: String)
    /// The medication list, whose "+" adds the first one.
    case medications
    /// Settings › Security (passkeys and two-factor).
    case security
    /// "About me": height, date of birth, sex.
    case aboutMe
    /// The capture picker, for the first measurement.
    case capture
    /// Settings › Integrations.
    case integrations
    /// Settings › Notifications (Telegram, ntfy).
    case notifications
    /// Settings › Assistant: the Coach switch, or the place for an own key.
    case assistant

    static let webSetupPath = "/onboarding"
    static let webAccessPath = "/settings/access"

    /// The route of a task id, `nil` for an id this build does not know.
    /// `resumesNatively` says whether the flow's current step has a native
    /// screen on this device.
    static func resolve(taskID: String, resumesNatively: Bool) -> SetupTaskRoute? {
        switch taskID {
        case "resume": resumesNatively ? .resumeFlow : .web(path: webSetupPath)
        case "medication": .medications
        case "second-factor": .security
        case "about-you": .aboutMe
        case "reading": .capture
        case "source": .integrations
        case "second-channel": .notifications
        case "coach": .assistant
        // The app has no page that creates a managed profile.
        case "managed-profile": .web(path: webAccessPath)
        default: nil
        }
    }
}

/// Performs a ``SetupTaskRoute`` with the ways the app already has.
@MainActor
struct SetupTaskPerformer {
    let router: AppRouter
    let onResumeFlow: () -> Void
    let openWeb: (String) -> Void

    func perform(_ route: SetupTaskRoute) {
        switch route {
        case .resumeFlow: onResumeFlow()
        case let .web(path): openWeb(path)
        case .medications: router.apply(.medications, isAuthenticated: true)
        case .security: router.apply(.settingsSecurity, isAuthenticated: true)
        case .aboutMe: router.apply(.aboutMe, isAuthenticated: true)
        case .capture: router.requestCapture()
        case .integrations: router.requestSettingsIntegrations()
        case .notifications: router.apply(.settingsNotifications, isAuthenticated: true)
        case .assistant: router.requestSettingsAssistant()
        }
    }
}
