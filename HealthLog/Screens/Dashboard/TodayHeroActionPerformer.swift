import SwiftUI

/// Goes where a ``TodayHeroActionRoute`` leads. One performer for the hints
/// of the hero ("Worth a look", "To do today") and for the ask card, so the
/// same intent opens the same place from both.
@MainActor
struct TodayHeroActionPerformer {
    let router: AppRouter
    let remindersStore: MeasurementRemindersStore
    let store: DailyDigestStore
    /// The Vorsorge manage surface, pushed by the dashboard.
    let onOpenVorsorge: () -> Void
    /// The upcoming-intakes sheet, the one-tap dose-logging surface.
    let onShowIntakes: () -> Void

    /// - Parameter railKind: the raw kind of the row the action stands on;
    ///   it decides where `checkup.view` leads.
    func perform(_ route: TodayHeroActionRoute, railKind: String) {
        switch route {
        case let .coachKeep(planId):
            Task { await store.coachCheckinKeep(planId: planId) }
        case let .coachLetGo(planId):
            Task { await store.coachCheckinLetGo(planId: planId) }
        case .coach:
            router.apply(.coach, isAuthenticated: true)
        case .intakes:
            // Operator b227: "Medikament fällig" opens the bottom
            // upcoming-intakes sheet, not the medication detail screen.
            onShowIntakes()
        case .integrations, .appleHealthSettings, .integration:
            openIntegrations(route)
        case .checkupFrontDoor:
            openVorsorge(railKind: railKind)
        case .checkupsList:
            // `visit.view` for several visits: Vorsorge, whose
            // "Nächster Termin" shows the soonest.
            router.focusVisit(nil)
            onOpenVorsorge()
        case let .visit(id):
            // One named visit: Vorsorge with that visit.
            router.focusVisit(id)
            onOpenVorsorge()
        case .insightsOverview:
            router.requestInsightsOverview()
        case let .insights(slug):
            router.apply(.insights(metric: slug), isAuthenticated: true)
        case .none:
            break
        }
    }

    /// `sync.reconnect` and #198's `sync.open`: the integrations list,
    /// or the quiet source's own page under it.
    private func openIntegrations(_ route: TodayHeroActionRoute) {
        switch route {
        case .appleHealthSettings: router.requestAppleHealthSettings()
        case let .integration(provider): router.requestIntegration(provider)
        default: router.requestSettingsIntegrations()
        }
    }

    /// The `checkup.view` front door, inheriting the retired standalone
    /// `VorsorgeTile`'s routing doctrine (operator b198: "take me straight to
    /// DOING it"). Resolves the soonest due reminder and branches on the
    /// shared `VorsorgeCard.primaryAction` seam (prefilled measure sheet,
    /// mental-wellbeing check-in), falling back to the manage list when the
    /// reminder cannot be captured or nothing is due. An `upcoming_visit` row
    /// carries the same intent and always opens the list
    /// (``VorsorgeNextDue/frontDoorReminder(forRailKind:reminders:now:calendar:)``).
    private func openVorsorge(railKind: String) {
        guard let due = VorsorgeNextDue.frontDoorReminder(
            forRailKind: railKind,
            reminders: remindersStore.reminders
        ) else {
            onOpenVorsorge()
            return
        }
        switch VorsorgeCard.primaryAction(for: due) {
        case let .measure(kind):
            router.requestMeasure(prefill: kind)
        case .checkIn:
            router.requestMentalWellbeingCheckIn()
        case .markDone:
            onOpenVorsorge()
        }
    }
}

extension TodayHeroHost {
    /// The top block's own read failed while the rest of Home stands: one
    /// line and the way to try again, in its place. The hero and the score
    /// row share it.
    static func retryCard(onRetry: @escaping () -> Void) -> some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                Text(verbatim: TodayHeroCopy.errorTitle)
                    .hlText(.rowTitle)
                HLButton(Text(verbatim: TodayHeroCopy.retry), variant: .secondary) {
                    onRetry()
                }
            }
        }
    }
}
