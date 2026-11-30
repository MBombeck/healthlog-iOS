import Foundation

/// **What one action of an ask does**, decided from its stable `intent` (and,
/// for a link, its web `href`). Pure, so every action kind of the contract
/// (#203, server `ask-intents.ts`) is pinned to its route without a view.
enum TodayAskRoute: Equatable {
    /// `dose.log`: the upcoming-intakes sheet, the app's one way to take a
    /// dose (it ends the dose's Live Activities like every other take).
    case takeDose
    /// `dose.snooze:<medicationId>`: the medication's own snooze.
    case snoozeDose(medicationId: String)
    /// `ask.later:<dismissKey>`: `POST /api/daily/digest/dismiss` with that key.
    case later(dismissKey: String)
    /// `relay.yes`, `relay.no` and `admin.notice.later`: the admin's answers.
    /// The server takes them from a browser session only (and sends no such
    /// ask to the app), so each leads to the server's admin page, where the
    /// answer is given. Nothing is hidden on the device alone.
    case relayYes
    case relayNo
    case noticeLater
    /// `admin.setup.open`: a page of the server's web interface.
    case web(path: String)
    /// Everything that only leads somewhere (open, reconnect, answer).
    case navigate(TodayHeroActionRoute)
    /// The emergency card's "Add" (`emergency_wallet`): the way the Wallet
    /// push goes, straight to PassKit's add sheet for a live pass, to Wallet
    /// for an installed one, else the Wallet card under About me.
    case emergencyWallet
    /// An intent this build does not know and that names no page.
    case none

    static let snoozePrefix = "dose.snooze:"
    static let laterPrefix = "ask.later:"

    /// `kind` is the ask's own (`DailyAsk.kind`). An ask of a kind with a
    /// way of its own in the app goes that way whatever its other actions
    /// name, so a new intent of the server never leaves it without one.
    static func resolve(_ action: DailyPriorityItem.Action, kind: String? = nil) -> TodayAskRoute {
        let intent = action.intent
        if let id = suffix(of: intent, after: snoozePrefix) { return .snoozeDose(medicationId: id) }
        if let key = suffix(of: intent, after: laterPrefix) { return .later(dismissKey: key) }
        if kind == DailyAsk.Kind.emergencyWallet.rawValue { return .emergencyWallet }
        switch intent {
        case "dose.log": return .takeDose
        case "relay.yes": return .relayYes
        case "relay.no": return .relayNo
        case "admin.notice.later": return .noticeLater
        case "admin.setup.open":
            guard let href = action.href, href.hasPrefix("/") else { return .none }
            return .web(path: href)
        default:
            let route = TodayHeroActionRoute.resolve(intent: intent, href: action.href)
            return route == .none ? .none : .navigate(route)
        }
    }

    /// Whether the row leaves the card the moment the action is tapped. An
    /// action that only opens something leaves the row where it is: nothing
    /// was answered yet.
    var takesRowAway: Bool {
        switch self {
        case .snoozeDose, .later: true
        case .takeDose, .relayYes, .relayNo, .noticeLater, .web, .navigate, .emergencyWallet, .none: false
        }
    }

    /// The server's admin page, where the admin rows are answered.
    static let adminPath = "/admin"

    /// The action that sets an ask aside on the server, the one a swipe on
    /// its row runs: the dose's snooze, else the later of the day. `nil` for
    /// a consent (the relay question is answered Yes or No, never put off),
    /// for the setup notice (its "later" is the admin page's) and for a row
    /// the server gave no later.
    static func laterAction(of ask: DailyAsk) -> DailyPriorityItem.Action? {
        ask.actions.first { action in
            switch resolve(action) {
            case .later, .snoozeDose: true
            default: false
            }
        }
    }

    /// What follows the prefix; `nil` without the prefix or with nothing
    /// after it. A dismiss key keeps its own colons.
    private static func suffix(of intent: String, after prefix: String) -> String? {
        guard intent.hasPrefix(prefix) else { return nil }
        let rest = String(intent.dropFirst(prefix.count))
        return rest.isEmpty ? nil : rest
    }
}

/// The rules of the top of Home behind ``ServerFeatureKey/dailyAsks``.
enum TodayHomeD {
    /// Whether Home shows the ask card and the score row in place of the
    /// morning read or the hero: the server lists `daily.asks`.
    static func isOn(featureKeys: String?) -> Bool {
        ServerFeatureKeys.isOpen(.dailyAsks, in: featureKeys)
    }

    /// Whether Home shows the medication compliance card with its ring. Not
    /// with the ask card (decided 27 Nov 2026): a dose that is due asks
    /// there, so no second place on Home offers the same take, and the
    /// three score rings are the only rings of the page. Adherence stays in
    /// the Medications tab and on a medication's page. Without the key the
    /// card stands as before.
    static func showsComplianceCard(homeD: Bool) -> Bool {
        !homeD
    }

    /// The categories a person may switch off for the ask card, in the web's
    /// order (`OPTIONAL_ASK_KINDS`). A dose past its time and the admin's
    /// questions always ask.
    static let optionalAskKinds: [HeroItemKind] = [
        .doseWindow, .preventiveCare, .upcomingVisit, .coachCheckin, .syncIssue, .featureOffer
    ]

    /// The switches this server takes: "Features" (`feature_offer`) only
    /// where the server lists `daily.ask-emergency-wallet`.
    static func offeredAskKinds(featureKeys: String?) -> [HeroItemKind] {
        let offers = ServerFeatureKeys.isOpen(.dailyAskEmergencyWallet, in: featureKeys)
        return optionalAskKinds.filter { $0 != .featureOffer || offers }
    }

    /// What a save of either picker may send. `feature_offer` goes to a
    /// server that lists the key or already stores the token, never to an
    /// older one (a `422`). It can reach a save unasked: a layout without
    /// the field resolves to every kind.
    static func sendable(_ kinds: [HeroItemKind], featureKeys: String?, stored: [String]?) -> [HeroItemKind] {
        let known = ServerFeatureKeys.isOpen(.dailyAskEmergencyWallet, in: featureKeys)
            || (stored ?? []).contains(HeroItemKind.featureOffer.rawValue)
        return known ? kinds : kinds.filter { $0 != .featureOffer }
    }
}
