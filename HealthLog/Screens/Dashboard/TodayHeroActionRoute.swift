import Foundation

/// **Where a "worth a look" rail action leads**, decided from its stable
/// `intent` (and, where the intent says so, its web `href`). Pure, so the map
/// is testable without the hero's environment; ``TodayHeroHost`` performs it.
///
/// The coach check-in's keep / let-go are the only MUTATING intents (they
/// carry the plan id after the ":"); every other intent is pure navigation.
/// An unknown intent that still carries an in-app insights href goes there;
/// otherwise it is a no-op, never a dead tap into a web path.
enum TodayHeroActionRoute: Equatable {
    case coachKeep(planId: String)
    case coachLetGo(planId: String)
    case coach
    /// The upcoming-intakes sheet.
    case intakes
    case integrations
    /// #198 (server 1.50) — `sync.open` / `sync.reconnect` of a quiet
    /// source (`/settings/integrations#apple-health`): the Apple Health page.
    case appleHealthSettings
    /// `sync.open` / `sync.reconnect` of a source that has a page of its own
    /// (`/settings/integrations#oura`). One without stays ``integrations``.
    case integration(IntegrationRoute)
    /// `checkup.view`: straight to doing the due check-up where it can be
    /// captured, else the Vorsorge list (Wave 2 / 2.6, v1.39.2).
    case checkupFrontDoor
    /// **#149 (server 1.44.0)** — `visit.view`: an upcoming appointment.
    /// Its `href` names the visit (`/checkups?visit=<id>`) or the visit list
    /// (`/checkups?view=visits`); the app has neither screen yet, so both open
    /// the Vorsorge list, as the appointment's `checkup.view` did before.
    case checkupsList
    /// VISIT — `visit.view` whose `href` names one visit
    /// (`/checkups?visit=<id>`): Vorsorge, with that visit under "Nächster
    /// Termin". Several visits (`?view=visits`) stay ``checkupsList``.
    case visit(id: String)
    case insightsOverview
    case insights(slug: String)
    case none

    static let coachKeepPrefix = "coach.checkin.keep:"
    static let coachLetGoPrefix = "coach.checkin.letGo:"

    static func resolve(intent: String, href: String?) -> TodayHeroActionRoute {
        if let id = planId(from: intent, prefix: coachKeepPrefix) { return .coachKeep(planId: id) }
        if let id = planId(from: intent, prefix: coachLetGoPrefix) { return .coachLetGo(planId: id) }
        switch intent {
        // Adjust opens the Coach (web seeds the composer via `?ask=`; the iOS
        // seed hand-off is a follow-up).
        case "coach.checkin.adjust": return .coach
        case "dose.log": return .intakes
        // HealthLog#1560 (server 1.50): the quiet-source row now rides
        // `sync.reconnect` too, with its source in the href, so both intents
        // lead by the href. No source named, the integrations list. The two
        // `sync_issue` rows differ by `status` / `labelKey`, never by intent.
        case "sync.reconnect", "sync.open":
            return syncOpen(href: href)
        case "checkup.view":
            // N4 (bughunt 6): the upcoming-visit item keeps this intent but
            // names its visit in `href` (`/checkups?visit=<id>`); open that
            // visit rather than the list without it.
            if case let .checkupsVisit(id) = DeepLinkRoute.fromPushPath(href ?? "") { return .visit(id: id) }
            return .checkupFrontDoor
        case "visit.view":
            if case let .checkupsVisit(id) = DeepLinkRoute.fromPushPath(href ?? "") { return .visit(id: id) }
            return .checkupsList
        case "ecg.view": return .insightsOverview
        case "milestone.view", "pulse.view":
            return insightsSlug(from: href).map { .insights(slug: $0) } ?? .insightsOverview
        default:
            return insightsSlug(from: href).map { .insights(slug: $0) } ?? .none
        }
    }

    /// #198 / HealthLog#1560: where `sync.open` and `sync.reconnect`
    /// lead, from the source in the href's fragment
    /// (`/settings/integrations#<source>`); without one, the list.
    static func syncOpen(href: String?) -> TodayHeroActionRoute {
        guard let href, let hash = href.firstIndex(of: "#") else { return .integrations }
        let source = String(href[href.index(after: hash)...])
        if source == SyncStalledPush.appleHealthSource { return .appleHealthSettings }
        return IntegrationRoute(source: source).map { .integration($0) } ?? .integrations
    }

    /// The plan id appended after a mutating coach intent's prefix.
    static func planId(from intent: String, prefix: String) -> String? {
        guard intent.hasPrefix(prefix) else { return nil }
        let id = String(intent.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    /// An Insights metric slug from a web `/insights/<slug>` (or
    /// `/insights#<frag>`) href; `nil` means the Insights overview.
    static func insightsSlug(from href: String?) -> String? {
        guard let href, href.contains("/insights") else { return nil }
        if let range = href.range(of: "/insights/") {
            let slug = href[range.upperBound...].prefix { $0 != "?" && $0 != "#" && $0 != "/" }
            return slug.isEmpty ? nil : String(slug)
        }
        if let hashIndex = href.firstIndex(of: "#") {
            let frag = href[href.index(after: hashIndex)...]
            return frag.isEmpty ? nil : String(frag)
        }
        return nil
    }
}
