import Foundation

/// **CU-34 (Brief C6) — the closed set of Today hero-item kinds.**
///
/// Mirrors the server `PRIORITY_ITEM_KINDS`
/// (`<server-repo>/src/lib/daily/priority-item.ts:29-38`)
/// verbatim — including the DECLARATION ORDER, which is load-bearing: the
/// widgets resolver (`coerceEnabledHeroItemKinds`,
/// `src/lib/dashboard-layout.ts:559-566`) throws away whatever order the client
/// stored and re-filters the set back into this sequence on every read. Keeping
/// the same order locally means the optimistic paint equals the value the next
/// GET echoes, so the picker never flickers into a different order after a save.
///
/// **Why this is its OWN enum and not ``DailyPriorityItem/Kind``.** The two sets
/// look alike but answer different questions and are not the same size today:
/// `DailyPriorityItem.Kind` is the RENDER vocabulary of a rail item the server
/// already decided to send (it currently models seven kinds and drives the row's
/// icon), while `HeroItemKind` is the CONFIGURATION vocabulary of
/// `enabledHeroItemKinds` — the eight kinds the server's Zod enum accepts on
/// `PUT /api/dashboard/widgets`. Sending a token outside that enum is a hard
/// `422`, so this type is the closed set the picker may ever emit.
/// ``HeroItemKindParityTests`` pins that every render kind is also a
/// configurable kind, so the two can drift apart only deliberately.
///
/// The eight kinds split into ACTIONABLE (`coach_checkin`, `dose_window`,
/// `preventive_care`, `sync_issue` — they clear when the user acts) and
/// OBSERVATIONAL (the remaining four — acknowledge-only, hence dismissible).
/// That distinction is the rail's business, not this picker's: the user may
/// switch off any of the eight.
public enum HeroItemKind: String, Codable, Sendable, CaseIterable, Hashable {
    case coachCheckin = "coach_checkin"
    case doseWindow = "dose_window"
    case preventiveCare = "preventive_care"
    case syncIssue = "sync_issue"
    case milestone
    case ecgNewRecording = "ecg_new_recording"
    case tensionWindow = "tension_window"
    case sameTimeBaseline = "same_time_baseline"
    /// An appointment today or tomorrow. The ninth kind of the server's
    /// tuple (appended there, so it is last here too); offered only by the
    /// ask card's switches (server 1.50, #203).
    case upcomingVisit = "upcoming_visit"
    /// The asks that offer a feature the person has not used yet (the
    /// emergency card for Wallet). No rail kind: the server's
    /// `ASK_ONLY_CATEGORIES`, appended after the rail kinds in
    /// `HERO_ITEM_KINDS` (server 1.50, #203). Only the ask card's
    /// switches offer it, and only behind `daily.ask-emergency-wallet`: an
    /// older server answers the token with a `422`.
    case featureOffer = "feature_offer"
    /// The ask for a rating of last night (`DailyAsk.kind` `sleep_rating`).
    /// The server's second ask-only category (server 1.51, #236), after
    /// `feature_offer` in `HERO_ITEM_KINDS`. Offered and sent only behind
    /// `sleep.night-rating`: an older server answers the token with a `422`.
    case sleepRating = "sleep_rating"

    /// The categories only the ask card knows (server `ASK_ONLY_CATEGORIES`).
    public static let askOnlyKinds: [HeroItemKind] = [.featureOffer, .sleepRating]

    /// The eight kinds the "Worth a look" picker offers, as it always did.
    /// `upcoming_visit` and the ask-only categories are not among them: that
    /// picker never showed them, and saving it leaves their stored choice as
    /// it is.
    public static let railKinds: [HeroItemKind] = allCases.filter { $0 != .upcomingVisit && !askOnlyKinds.contains($0) }

    /// Server `.max(PRIORITY_ITEM_KINDS.length)` on the widgets PUT schema
    /// (`route.ts:157-160`) — the whole catalogue, i.e. "select everything" is
    /// the largest legal payload.
    public static let maxSelected = HeroItemKind.allCases.count

    /// The header a layout save names the kinds the app knows in, behind
    /// ``ServerFeatureKey/dashboardHeroItemKindsDeclared``. The server reads
    /// it as a comma-separated set (`heldHeroItemKinds`, `merge-stored.ts`).
    public static let declaredHeader = "X-HealthLog-Hero-Item-Kinds"

    /// Every kind the app knows, `feature_offer` included, comma-separated in
    /// the server's `HERO_ITEM_KINDS` order. `sleep_rating` only where the
    /// server lists `sleep.night-rating`: the app shows that switch and the
    /// ask there and nowhere else, so it names the category nowhere else.
    public static func declaredHeaderValue(featureKeys: String?) -> String {
        let rates = ServerFeatureKeys.isOpen(.sleepNightRating, in: featureKeys)
        return allCases.filter { $0 != .sleepRating || rates }.map(\.rawValue).joined(separator: ",")
    }

    /// Localized picker label. German values are taken VERBATIM from the web
    /// reference (`messages/de.json` → `dashboard.heroItems`), which the parity
    /// glossary names as the source of truth for German terminology — the same
    /// item type must not be called two different things on two clients.
    public var label: String {
        switch self {
        case .coachCheckin:
            String(localized: "Coach check-ins", comment: "Today hero item kind — coach_checkin")
        case .doseWindow:
            String(localized: "Medication doses", comment: "Today hero item kind — dose_window")
        case .preventiveCare:
            // No `comment:` on purpose — this key already exists in the catalogue
            // (MoreScreen hub row, same word, same German value "Vorsorge"), and
            // a second call site introducing a comment would only churn the
            // catalogue entry.
            String(localized: "Preventive care")
        case .syncIssue:
            String(localized: "Sync issues", comment: "Today hero item kind — sync_issue")
        case .milestone:
            String(localized: "Milestones", comment: "Today hero item kind — milestone")
        case .ecgNewRecording:
            String(localized: "New ECG recordings", comment: "Today hero item kind — ecg_new_recording")
        case .tensionWindow:
            String(localized: "Tension windows", comment: "Today hero item kind — tension_window")
        case .sameTimeBaseline:
            String(localized: "Same-time activity", comment: "Today hero item kind — same_time_baseline")
        case .upcomingVisit:
            String(localized: "settings.dashboard.asks.kind.visits")
        case .featureOffer:
            String(localized: "settings.dashboard.asks.kind.featureOffer")
        case .sleepRating:
            String(localized: "settings.dashboard.asks.kind.sleepRating")
        }
    }
}
