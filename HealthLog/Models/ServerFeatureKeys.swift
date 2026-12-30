import Foundation

/// #191 — the capability keys of `GET /api/version` `features` that are not
/// part of the medication contract (``MedicationCapability`` keeps those in
/// the App Group for the extensions). These are read by the app alone.
///
/// A key is present or absent; an answer without `features` is a server
/// before 1.49.0 and opens nothing. Unknown (never probed) is closed.
public enum ServerFeatureKey: String, CaseIterable, Sendable {
    /// `doseOffset` on `GET /api/symptoms/events` and on day events.
    case dayDoseOffset = "day.dose-offset"
    /// `operatorDecision` and `canDecide` on `push.relay` of `/api/auth/me`.
    case relayOperatorDecision = "push.relay-operator-decision"
    /// `GET /api/devices/me/push-diagnostics`.
    case deviceDiagnostics = "push.device-diagnostics"
    /// `POST /api/documents/inbound/{id}/lab-values` (server 1.50.0): lab values
    /// read by rule, without AI. A server without the key (1.49 and older)
    /// never shows the button. Never gated on the version number.
    case documentLabValues = "documents.lab-values-extract"
    /// `GET /api/insights/context` (server 1.50.0, #200): medication,
    /// illness and cycle marks on the metric charts. Without the key (1.49 and
    /// older) every chart draws as before.
    case chartContext = "insights.chart-context"
    /// `GET /api/daily/morning` (server 1.50.0, #203): the morning read
    /// at the top of Home. Without the key (1.49 and older) Home shows the
    /// day's read from the digest exactly as before.
    case dailyMorning = "daily.morning"
    /// `GET /api/measurements/series?kinds=a,b,c` (server 1.50.0, #204):
    /// up to eight series of one window in one request
    /// (``MeasurementSeriesBatcher``). Without the key each kind is asked
    /// for on its own, as before.
    case seriesKinds = "measurements.series-kinds"
    /// `HEADACHE` (category COGNITIVE) on the side-effect routes (server
    /// 1.50.0, #201). Without the key the picker offers the 21 entries
    /// as before; a stored `HEADACHE` row reads as headache either way.
    case sideEffectHeadache = "medication.side-effect-headache"
    /// `lowStockTriggerDays` on the medication list, detail, create and edit
    /// answers (server 1.50.0, #201). Without the key the app derives the
    /// trigger itself (``MedicationLowStockTrigger``), as before.
    case lowStockTrigger = "medication.low-stock-trigger"
    /// `emergencyCard.wallet.apple` on `/api/auth/me` and the signed pass at
    /// `GET /api/emergency-card/wallet/apple/pass` (server 1.50.0, #193).
    /// Without the key the app shows no Wallet card and asks for nothing.
    case emergencyCardAppleWallet = "profile.emergency-card-apple-wallet"
    /// `state`, `relayAction` and `relayHintDismissed` on
    /// `emergencyCard.wallet.apple`, and `POST
    /// /api/emergency-card/wallet/apple/relay-hint` (server 1.50.0, #193
    /// relay gate). Without it the card renders from `available` as before.
    case emergencyCardAppleWalletState = "profile.emergency-card-apple-wallet-state"
    /// The "ready for Wallet" push `EMERGENCY_CARD_WALLET_READY` and `POST
    /// /api/emergency-card/wallet/apple/ready-push/dismiss` (server 1.50.0,
    /// #193, HealthLog#1587). Without it a tap and a swipe-away do what
    /// they did before.
    case emergencyCardWalletReadyPush = "profile.emergency-card-wallet-ready-push"
    /// `value.origin` and `value.deviceSource` on RECOVERY_SCORE,
    /// STRESS_SCORE and STRAIN_SCORE of `GET /api/insights/derived`, and the
    /// pillar weights of the health score (server 1.50.0, #203,
    /// HealthLog#1603). With the key the score label comes from `origin`
    /// alone; without it (1.49 and older) the app labels as it did before.
    case scoreOrigin = "insights.score-origin"
    /// The score page "Verlauf" (server 1.50, #203, concept C):
    /// `components[].observed|usual|valuesRoute`, `value.comparison.mean30`,
    /// `value.method` and `day` on `GET /api/insights/derived`. With the key
    /// readiness, the sleep score and the health score open the page with
    /// the day picker and the 30 day bars; without it the page stays as it
    /// was.
    case scoreDetailV2 = "insights.score-detail-v2"
    /// `targets[].result` on `GET /api/medications/{id}/efficacy` (server
    /// 1.50.0, #205): the before/after comparison as one sentence in the
    /// reader's language. With the key the effect card shows that sentence
    /// and words none of its own; without it (1.49 and older) the card reads
    /// as before.
    case efficacyResult = "medication.efficacy-result"
    /// `GET /api/integrations/overview` (server 1.50.0, #203): one row
    /// per data source and delivery channel with the server's status word.
    /// With the key Settings › Integrations lists what that read sends, in
    /// its order; without it (1.49 and older) the list reads the provider
    /// status routes as before.
    case integrationsOverview = "integrations.overview"
    /// `dismissedHints` on `/api/auth/me` and `PATCH
    /// /api/auth/me/dismissed-hints` (server 1.50.0, #203): the one-time
    /// hints the account has closed. With the key a hint the app shares with
    /// the web stays closed on every device; without it nothing is asked.
    case accountDismissedHints = "account.dismissed-hints"
    /// `asks` on `GET /api/daily/digest` and `scores` on `GET
    /// /api/daily/morning` (server 1.50.0, #203, server PR #1622): the
    /// ask card and the score row at the top of Home. Without the key Home
    /// shows the morning read or the hero exactly as before.
    case dailyAsks = "daily.asks"
    /// `shortLabel` on the scores of `GET /api/daily/morning` and on `score`
    /// of `GET /api/daily/digest` (server 1.50.0, #203, merged as
    /// 3d69a134): each score's name for a one-line slot, worded by the
    /// server. Without the key, or without the field (an older digest in a
    /// cache), the score row shows the full glossary name.
    case dailyScoresShortLabels = "daily.scores-short-labels"
    /// `shortLabel` on every score of the Insights routes (the derived
    /// scores' `value`, the snapshot health score; server 1.50.0, #203):
    /// the score's one-line name for the compact row. With the key the tile
    /// shows it; without it (and where the field is missing) the tile keeps
    /// the name it had.
    case insightsScoreShortLabels = "insights.scores-short-labels"
    /// `tiles.comparison` on `GET /api/dashboard/snapshot` (server 1.50.0):
    /// per tile, the band and the side of its two means against the target
    /// range, judged by the server. Without the key a tile colours nothing
    /// and names no deviation.
    case dashboardTileComparisonBands = "dashboard.tile-comparison-bands"
    /// `insuranceNumberCountry` and `insuranceGroupNumber` on the profile
    /// routes, `insuranceNumberDisplay` on `GET /api/user/profile` (server
    /// 1.50.0, #203): the insurance number checked under its country.
    /// Without the key the app sends no country and the number stays a KVNR.
    case profileInsuranceNumberCountry = "profile.insurance-number-country"
    /// `sports` and `sources` on the first page of `GET /api/workouts`
    /// (server 1.50.0, #203): the sport filter of the workouts page is
    /// built from them. Without the key the page has no filter, as before.
    case workoutsListVocabulary = "workouts.list-vocabulary"
    /// `change` on every `summary` entry of `GET /api/activity/calendar`
    /// (server 1.50.0, #203), shown as served under the workouts summary.
    case activityCalendarChange = "activity.calendar-change"
    /// The `workouts` list with `summary` and `summaryMeasure` on `GET`/`PUT
    /// /api/settings/module-list-layout` (server 1.50.0, #203). Without
    /// the key the workouts page shows no summary and writes nothing.
    case workoutsSummaryLayout = "settings.workouts-summary-layout"
    /// `GET`/`POST /api/imaging` and `GET`/`PATCH`/`DELETE /api/imaging/{id}`
    /// (server 1.50.0, #203): imaging exams beside the lab results, with
    /// the module key `imaging`. Without the key the app shows no exams page.
    case recordsImaging = "records.imaging"
    /// The `emergency_wallet` ask and the `feature_offer` value of
    /// `enabledHeroItemKinds` (server 1.50.0, #203, server PR #1669).
    /// With the key the ask card's switches offer "Features"; without it the
    /// app never sends the token, which an older server refuses with a `422`.
    case dailyAskEmergencyWallet = "daily.ask-emergency-wallet"
    /// A plain `YYYY-MM-DD` on every date-only input (server 1.50.0, #203,
    /// server PR #1687): allergy `onsetAt`, the lab sample day of a scanned
    /// report, and the like. "Not in the future" is judged per calendar day in
    /// the profile's zone, so today is always allowed. Without the key the app
    /// sends the noon-anchored instant, clamped to now, as before
    /// (``DateOnlyInput``).
    case recordsDateOnlyInput = "records.date-only-input"
    /// `X-HealthLog-Hero-Item-Kinds` on `PUT /api/dashboard/widgets` (server
    /// 1.50.0, #203, server PR #1697). A Bearer write keeps the stored
    /// state of every ask-only category (`feature_offer`) the header does not
    /// name, so builds before 1.1 cannot switch the offers off by writing back
    /// the kinds they know. With the key the app names every kind it knows
    /// (``HeroItemKind/declaredHeaderValue``); without it no header is sent.
    case dashboardHeroItemKindsDeclared = "dashboard.hero-item-kinds-declared"
    /// `GET /api/seizures/events/{id}` (server 1.50.0): one seizure by its
    /// id, also one older than the diary's window. Without the key the app
    /// finds such a seizure by reading the diary over a longer period.
    case seizuresEventRead = "seizures.event-read"
    /// The person's own rating of a night (server 1.51, #236, server PR
    /// #2047): `rating` on `GET /api/sleep/night`, `PUT /api/sleep/rating`,
    /// the `sleep_rating` ask on Home and its `enabledHeroItemKinds` switch.
    /// Without the key the app shows none of it and never names the
    /// category, which an older server refuses with a `422`.
    case sleepNightRating = "sleep.night-rating"
    /// The start page's score row as the person chose it (server 1.51, dev
    /// #232): `heroRings` and the scores `recovery`, `medications` and
    /// `cycle` on `GET /api/daily/morning`, the `CYCLE` ring and no cap on
    /// `selectedScoreRings` and `heroRingOrder`. Three rings by default, as
    /// many as the person picks. Without the key the row and its picker stay
    /// as they were: three rings at most, the Health score always first.
    case dashboardHeroRings = "dashboard.hero-rings"
    /// A treatment series links any number of conditions (server 1.51, dev
    /// #239): `episodeIds` on its writes, `conditions` on every read. Without
    /// the key the form keeps the one condition (`episodeId`) as before.
    case treatmentSeriesConditions = "care.treatment-series-conditions"
    /// `GET /api/insights/intraday?kind=spo2|hrv` (server 1.51.0, #215):
    /// the day curve of SpO2 and HRV readings on those two metric pages, drawn
    /// like the pulse day curve. Without the key the pages show no day curve
    /// and ask for nothing.
    case vitalIntraday = "insights.vital-intraday"
    /// `tiles.order` is the saved order alone (server 1.51): no tile moves up
    /// for attention, and `widgets[].pinned` is gone, dropped from a PUT and
    /// never served. With the key the tile menu offers no "Always in the
    /// row", the row ignores pins and a save sends none; without it (1.50)
    /// the pin works as before.
    case dashboardSavedTileOrder = "dashboard.saved-tile-order"
    /// `GET /api/practitioners/suggestions` (server 1.51): the practices and
    /// specialties the address book already holds, offered while an entry is
    /// added. Without the key the form offers none.
    case practitionerSuggestions = "practitioners.suggestions"
    /// Questions on a visit (server 1.51.0, #311): `questions` on the
    /// visit reads, the routes for one question and the report entry
    /// `VISIT_QUESTIONS`. Without the key the card stays away
    /// (``VisitQuestionsContract``).
    case encounterQuestions = "encounters.questions"
    /// The guided home blood pressure week (server 1.51.0, #308):
    /// `/api/measurements/blood-pressure/home-week`, its reminders and its
    /// part of the doctor report. Without the key the blood pressure page, the
    /// capture sheet and Home stay as they were and nothing is asked.
    case bloodPressureWeek = "measurements.bp-home-week"
    /// What the server offers to log as a side effect of each medication
    /// (server 1.51.0, #302): `taxonomy` and `entryLabel` on `GET
    /// /api/medications/{id}/side-effects`, and the entries `SKIN_REACTION`
    /// and `OTHER`, which an older server refuses with a `422`. Without the
    /// key the picker keeps its built-in list.
    case sideEffectTaxonomy = "medication.side-effect-taxonomy"
    /// Four more parts of the readiness (`load`, `sleepDebt`, `temperature`,
    /// `spo2`, also in the recovery) and `effort` in the strain's method
    /// (server 1.51.0, PR #2277). Served only to a read that names the key
    /// (``DeclaredNewNames``); without it the rows of 1.50.
    case readinessNightParts = "insights.readiness-night-parts"
    /// The nutrients a meal brings (`chloride`, `folic_acid`, `trans_fat`,
    /// `unsaturated_fat`, `energy_from_fat`) on `GET /api/nutrients` (server
    /// 1.51.0, PR #2277), held back like ``readinessNightParts``.
    case nutrientMealCodes = "nutrients.meal-codes"
    /// `earlierSlots=true` on `GET /api/medications/{id}/dose-history` (server
    /// 1.51.0, HealthLog #2279): the slots of a day from before the medication
    /// was added. Without the key the form asks and offers as before.
    case doseHistoryEarlierSlots = "medication.dose-history-earlier-slots"
}

/// Where the app keeps the non-medication keys of the last `/api/version`
/// answer: one newline-joined string in the standard defaults, so a view can
/// observe it through `ServerFeatureKeys.observed` (never `@AppStorage`).
public enum ServerFeatureKeys {
    public static let defaultsKey = "hl.server.featureKeys"

    /// Replaces the remembered keys with the known ones among `features`.
    public static func record(_ features: [String], defaults: UserDefaults = .standard) {
        defaults.set(joined(features), forKey: defaultsKey)
    }

    public static func forget(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }

    /// The remembered list as stored (for ``ImagingModule`` and the like).
    public static func storedValue(defaults: UserDefaults = .standard) -> String? {
        defaults.string(forKey: defaultsKey)
    }

    public static func isOpen(_ key: ServerFeatureKey, defaults: UserDefaults = .standard) -> Bool {
        isOpen(key, in: defaults.string(forKey: defaultsKey))
    }

    /// Whether `key` is in a stored list (the `@AppStorage` value).
    public static func isOpen(_ key: ServerFeatureKey, in stored: String?) -> Bool {
        guard let stored else { return false }
        return stored.split(separator: "\n").contains { $0 == key.rawValue }
    }

    /// The known keys among `features`, sorted and newline-joined.
    static func joined(_ features: [String]) -> String {
        let known = Set(features.compactMap(ServerFeatureKey.init(rawValue:))).map(\.rawValue)
        return known.sorted().joined(separator: "\n")
    }
}
