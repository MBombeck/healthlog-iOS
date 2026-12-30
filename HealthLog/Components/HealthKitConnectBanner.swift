import SwiftUI

/// Top-of-Dashboard banner that surfaces when HealthKit is not (fully) connected.
///
/// **Why it exists** (F1-Diagnose §R1):
/// User mit ältern Onboarded-Accounts können in einem State landen, in dem
/// HealthLog keinen HK-Read mehr hat (Permission abgelaufen, Type abgelehnt,
/// oder "Später"-Tap im Onboarding). Es gab bisher keinen In-App-Pfad,
/// das zu reparieren. Dieser Banner ist der Recovery-Affordance.
///
/// Surface-Rules (siehe `HKReadinessStore.shouldShowDashboardBanner`):
/// - `.notRequested` → "Apple Health nicht verbunden" + Connect-CTA.
/// - `.partiallyGranted` → "Apple Health nicht verbunden" + Connect-CTA
///   (re-prompted für die fehlenden Types).
/// - `.denied` → "Apple Health nicht verbunden" + Connect-CTA (HK system sheet
///   öffnet nach explizitem Denied nicht mehr; der Tap führt den User implizit
///   zum re-request, das System reagiert dann durch Aufruf der Einstellungen).
/// - `.fullyGranted` / `.unknown` → Banner versteckt.
///
/// Dismissal: das Wegwischen setzt einen 24h-Cooldown im Store; der Hinweis
/// erscheint danach automatisch wieder, bis der User wirklich verbindet.
/// Gezeichnet als der eine Hinweis der Startseite (``HomeNoticeCard``).
public struct HealthKitConnectBanner: View {
    @Environment(HKReadinessStore.self) private var readiness
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init() {}

    public var body: some View {
        if readiness.shouldShowDashboardBanner {
            HomeNoticeCard(
                ask: Self.ask(for: readiness.state),
                isPending: readiness.isRequestingAuthorization,
                onAction: { Task { await readiness.requestAuthorization() } },
                onHide: { readiness.dismissBanner() }
            )
            .transition(transition)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: readiness.shouldShowDashboardBanner)
        }
    }

    private var transition: AnyTransition {
        reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top))
    }

    static func ask(for state: HKReadinessStore.ConnectionState) -> DailyAsk {
        let line = switch state {
        case .partiallyGranted: String(localized: "healthkit.notice.partial")
        case .denied: String(localized: "healthkit.notice.denied")
        default: String(localized: "healthkit.notice.connect")
        }
        return .notice(
            "apple_health",
            title: String(localized: "Apple Health not connected"),
            line: line,
            actionKey: actionKey(for: state)
        )
    }

    /// iOS shows its sheet only once; after a no the way leads to Settings.
    static func actionKey(for state: HKReadinessStore.ConnectionState) -> String {
        if case .denied = state { return "daily.action.open" }
        return "daily.action.reconnectShort"
    }
}
