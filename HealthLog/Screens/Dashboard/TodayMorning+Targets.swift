import SwiftUI

/// Where a part of the morning read leads (Alex, 28 Nov 2026: "heute führt
/// nichts irgendwohin"). The sentence opens the daily briefing, the health
/// score's ring its page, last night the sleep score's page, today different
/// the readiness page, and a line that names a value out of its range that
/// value's page.
enum TodayMorningTarget: Equatable {
    /// A score's own page, the sheet the score row of Home D opens.
    case score(TodayScoreTile.Score)
    /// An app page from a link of the server.
    case route(TodayHeroActionRoute)
    /// Nothing to open.
    case none
}

extension TodayMorningPresentation {
    /// The card's page: last night the sleep score's, today different with
    /// a ring the readiness page; a card without a score its link (the
    /// signal card on the Insights overview for values out of range).
    static func target(for card: DailyMorning.Card) -> TodayMorningTarget {
        if card.kindToken == .night { return .score(.sleep) }
        if card.ring != nil { return .score(.readiness) }
        let route = route(href: card.href)
        return route == .none ? .none : .route(route)
    }

    /// A line's own page, where the server links it (a value out of its
    /// range, `href` of the value's page). A line without a link opens
    /// nothing of its own; the card's tap stands for it.
    static func target(for line: DailyMorning.Line) -> TodayMorningTarget {
        guard let href = line.href, !href.isEmpty else { return .none }
        let route = route(href: href)
        return route == .none ? .none : .route(route)
    }

    /// The daily briefing, which stands at the top of the Insights overview.
    static func openBriefing(_ router: AppRouter) {
        router.requestInsightsOverview()
    }

    /// An app page a link names.
    static func open(_ route: TodayHeroActionRoute, router: AppRouter) {
        switch route {
        case .insightsOverview: router.requestInsightsOverview()
        case let .insights(slug): router.apply(.insights(metric: slug), isAuthenticated: true)
        default: break
        }
    }

    /// What VoiceOver says a tap on the card does.
    static func accessibilityHint(for target: TodayMorningTarget) -> String? {
        switch target {
        case let .score(score): TodayHeroCopy.ringLink(metric: TodayScoreRowPresentation.name(of: score))
        case .route: String(localized: "dashboard.morning.opensInsights")
        case .none: nil
        }
    }
}
