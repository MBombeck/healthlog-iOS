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
    /// `sleep.rate` (`sleep_rating`, server 1.51, #236): the sheet with
    /// the five faces; one tap saves last night's rating and closes it.
    case rateSleep
    /// `bp_week_offer` (#308): the sheet that starts the week.
    case startBloodPressureWeek
    /// An intent this build does not know and that names no page.
    case none

    static let snoozePrefix = "dose.snooze:"
    static let laterPrefix = "ask.later:"
    static let sleepRateIntent = "sleep.rate"

    /// `kind` is the ask's own (`DailyAsk.kind`). An ask of a kind with a
    /// way of its own in the app goes that way whatever its other actions
    /// name, so a new intent of the server never leaves it without one.
    static func resolve(_ action: DailyPriorityItem.Action, kind: String? = nil) -> TodayAskRoute {
        let intent = action.intent
        if let id = suffix(of: intent, after: snoozePrefix) { return .snoozeDose(medicationId: id) }
        if let key = suffix(of: intent, after: laterPrefix) { return .later(dismissKey: key) }
        if kind == DailyAsk.Kind.emergencyWallet.rawValue { return .emergencyWallet }
        if kind == DailyAsk.Kind.sleepRating.rawValue || intent == sleepRateIntent { return .rateSleep }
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

    /// The way of an action of `ask`. The offer of a blood pressure week
    /// opens its sheet from its first action alone: its "No" goes by its own
    /// intent and can never start one.
    static func resolve(_ action: DailyPriorityItem.Action, of ask: DailyAsk) -> TodayAskRoute {
        if ask.kindToken == .bloodPressureWeekOffer {
            return action == ask.primaryAction ? .startBloodPressureWeek : resolve(action)
        }
        return resolve(action, kind: ask.kind)
    }

    /// Whether the row leaves the card the moment the action is tapped. An
    /// action that only opens something leaves the row where it is: nothing
    /// was answered yet.
    var takesRowAway: Bool {
        switch self {
        case .snoozeDose, .later: true
        case .takeDose, .relayYes, .relayNo, .noticeLater, .web, .navigate, .emergencyWallet, .rateSleep, .startBloodPressureWeek,
             .none: false
        }
    }

    /// The server's admin page, where the admin rows are answered.
    static let adminPath = "/admin"

    /// The action that sets an ask aside on the server, the one a swipe on
    /// its row runs: the dose's snooze, else the later of the day. `nil` for
    /// a consent (the relay question is answered Yes or No, never put off),
    /// for the setup notice (its "later" is the admin page's), for the offer
    /// of a blood pressure week (also a Yes or No) and for a row the server
    /// gave no later.
    static func laterAction(of ask: DailyAsk) -> DailyPriorityItem.Action? {
        guard ask.kindToken != .bloodPressureWeekOffer else { return nil }
        return ask.actions.first { action in
            switch resolve(action) {
            case .later, .snoozeDose: true
            default: false
            }
        }
    }

    /// `ask` without a snooze that could do nothing: `canSnooze` says it of the
    /// medication's dose. Last evening's has no row of today to hold it, and
    /// the medication's page offers none either.
    static func offered(_ ask: DailyAsk, canSnooze: (String) -> Bool) -> DailyAsk {
        let actions = ask.actions.filter { action in
            guard case let .snoozeDose(id) = resolve(action) else { return true }
            return canSnooze(id)
        }
        guard actions.count != ask.actions.count else { return ask }
        return DailyAsk(
            kind: ask.kind, tier: ask.tier, itemKey: ask.itemKey, title: ask.title, body: ask.body,
            subject: ask.subject, actions: actions, learnMore: ask.learnMore
        )
    }

    /// The night a `sleep_rating` ask asks about: the wake day its key names
    /// (`sleep_rating:<today>`), else today in the profile zone. The server
    /// takes the rating for that day, the web sends the same.
    static func sleepRatingDay(of ask: DailyAsk, now: Date = .now, timeZone: TimeZone = ProfileDay.timeZone) -> String {
        let prefix = DailyAsk.Kind.sleepRating.rawValue + ":"
        if let day = suffix(of: ask.itemKey, after: prefix), SleepNightRepository.date(fromDayKey: day) != nil {
            return day
        }
        return ProfileDay.key(for: now, timeZone: timeZone)
    }

    /// What follows the prefix; `nil` without the prefix or with nothing
    /// after it. A dismiss key keeps its own colons.
    private static func suffix(of intent: String, after prefix: String) -> String? {
        guard intent.hasPrefix(prefix) else { return nil }
        let rest = String(intent.dropFirst(prefix.count))
        return rest.isEmpty ? nil : rest
    }
}

/// **The save behind the `sleep_rating` ask's sheet** (server 1.51, dev
/// #236), apart from the view so the whole way is tested: the level goes to
/// `PUT /api/sleep/rating` for the night the ask names; once it landed,
/// `settled` takes the row off the card and reads the digest again. A
/// failed save leaves the row and says why.
@MainActor
enum SleepRatingAsk {
    static func rate(
        _ ask: DailyAsk,
        _ level: SleepRatingLevel,
        now: Date = .now,
        save: (String, SleepRatingLevel) async throws -> SleepRatingSaveOutcome,
        settled: () -> Void
    ) async -> SleepRatingSaveFailure? {
        do {
            _ = try await save(TodayAskRoute.sleepRatingDay(of: ask, now: now), level)
        } catch {
            return SleepRatingSaveFailure(error)
        }
        settled()
        return nil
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
        .doseWindow, .preventiveCare, .upcomingVisit, .coachCheckin, .syncIssue, .featureOffer, .sleepRating
    ]

    /// The switches this server takes: "Features" (`feature_offer`) only
    /// where the server lists `daily.ask-emergency-wallet`, "Sleep rating"
    /// (`sleep_rating`) only where it lists `sleep.night-rating`.
    static func offeredAskKinds(featureKeys: String?) -> [HeroItemKind] {
        optionalAskKinds.filter { kind in
            guard let key = gate(of: kind) else { return true }
            return ServerFeatureKeys.isOpen(key, in: featureKeys)
        }
    }

    /// What a save of either picker may send. An ask-only category goes to a
    /// server that lists its key or already stores the token, never to an
    /// older one (a `422`). It can reach a save unasked: a layout without
    /// the field resolves to every kind.
    static func sendable(_ kinds: [HeroItemKind], featureKeys: String?, stored: [String]?) -> [HeroItemKind] {
        kinds.filter { kind in
            guard let key = gate(of: kind) else { return true }
            return ServerFeatureKeys.isOpen(key, in: featureKeys) || (stored ?? []).contains(kind.rawValue)
        }
    }

    /// The features key a category waits for, `nil` for one every server
    /// with the ask card takes.
    private static func gate(of kind: HeroItemKind) -> ServerFeatureKey? {
        switch kind {
        case .featureOffer: ServerFeatureKey.dailyAskEmergencyWallet
        case .sleepRating: ServerFeatureKey.sleepNightRating
        default: nil
        }
    }
}
