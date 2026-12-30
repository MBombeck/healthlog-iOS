import Foundation

/// **The value half of the correlation-discovery block.**
///
/// Split out of `InsightsCorrelationsDiscoveryBlock.swift` on 2026-08-23 (Plan
/// 17-06), when C1's drill-in mapping pushed the view type past SwiftLint's
/// `type_body_length` ceiling. What moved is deliberately **values, not views**:
/// the curated channel table, the label resolvers, the Coach scope mapping and
/// C1's channel → Insights-page mapping are pure `nonisolated static` functions
/// with no SwiftUI in them at all, and the unit suites already address them
/// through the type name rather than through the rendering.
///
/// (Phase 15 lost a file split to the opposite choice — moving a VIEW carried an
/// `HLButton` legacy variant into a new file and moved a `UIStandardBaseline`
/// row with it. Nothing here matches any E5 rule pattern, so the ratchet is
/// untouched by construction.)
extension InsightsCorrelationsDiscoveryBlock {
    /// Stable VoiceOver state for the overview disclosure.
    nonisolated static func disclosureAccessibilityValue(
        isExpanded: Bool,
        locale: Locale = .current
    ) -> String {
        localized(isExpanded ? "Expanded" : "Collapsed", locale: locale)
    }

    /// M3 (bughunt 6): the channel keys the server actually sends
    /// (`correlation-discovery.ts`, `DISCOVERY_BEHAVIOURS` / `_OUTCOMES` and the
    /// extended channels), each named like the web's
    /// `insights.correlation.channel.<KEY>`. The app's own table spoke
    /// `STEPS` and `BODY_MASS` while the server sends `ACTIVITY_STEPS` and
    /// `WEIGHT`, so most headlines fell back to "activity steps" in English.
    private nonisolated static let serverChannels: Set<String> = [
        "WEIGHT", "BLOOD_GLUCOSE", "BLOOD_PRESSURE_SYS", "BLOOD_PRESSURE_DIA", "ACTIVITY_STEPS",
        "SLEEP_DURATION", "HEART_RATE_VARIABILITY", "RESTING_HEART_RATE", "TIME_IN_DAYLIGHT", "MOOD",
        "PULSE", "MEDICATION_COMPLIANCE", "SYMPTOM_SEVERITY", "ENV_TEMP_MEAN", "ENV_TEMP_MIN",
        "ENV_SUNSHINE", "ENV_DAYLIGHT", "ENV_PRECIP", "ENV_PRESSURE_MEAN", "ENV_PRESSURE_DELTA",
        "ENV_PM25", "ENV_OZONE_8H", "ENV_POLLEN_MAX", "HRV_RMSSD", "HYDRATION", "CAFFEINE",
        "ENERGY_BALANCE", "ALCOHOL", "WORKOUT_MINUTES", "TRAINING_LOAD", "EXERCISE_MINUTES",
        "STAND_MINUTES", "MINDFUL_MINUTES", "STATE_OF_MIND_VALENCE", "INDOOR_CO2",
        "INDOOR_TEMPERATURE", "INDOOR_HUMIDITY"
    ]

    /// Ids of the app's earlier curated table that the server does not use.
    /// Kept so a stored pair or an older server still reads in the app's words.
    private nonisolated static let legacyChannelKeys: [String: String] = [
        "STEPS": "steps",
        "ACTIVE_ENERGY": "active energy",
        "STAND_HOURS": "stand hours",
        "SLEEP_EFFICIENCY": "sleep efficiency",
        "RESPIRATORY_RATE": "respiratory rate",
        "BODY_MASS": "body weight",
        "VO2_MAX": "cardio fitness",
        "WATER": "water intake"
    ]

    /// Rated mood factor (`FACTOR:<name>`) and nutrient (`NUTRIENT:<code>`)
    /// channels, framed like the web (`channelFactor`, `channelNutrient`).
    private nonisolated static let factorPrefix = "FACTOR:"
    private nonisolated static let nutrientPrefix = "NUTRIENT:"

    /// The catalog key for a channel the app can name itself, `nil` otherwise.
    private nonisolated static func catalogKey(for channel: String) -> String? {
        if serverChannels.contains(channel) { return "insights.correlation.channel.\(channel)" }
        return legacyChannelKeys[channel]
    }

    /// Human-readable label per channel id (behaviour OR outcome).
    /// Unknown ids fall back to a de-snaked form of the raw id so a later
    /// server channel still renders legibly (forward-compatible).
    nonisolated static func label(for channel: String, locale: Locale = .current) -> String {
        if channel.hasPrefix(factorPrefix) {
            let factor = channel.dropFirst(factorPrefix.count)
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: "-", with: " ")
                .lowercased()
            return localizedFormat("insights.correlation.channelFactor %@", factor, locale: locale)
        }
        if channel.hasPrefix(nutrientPrefix) {
            let code = String(channel.dropFirst(nutrientPrefix.count))
            let nutrient = NutrientCode(rawValue: code).map(NutrientDisplay.name(for:)) ?? prettify(code)
            return localizedFormat("insights.correlation.channelNutrient %@", nutrient, locale: locale)
        }
        guard let key = catalogKey(for: channel) else { return prettify(channel) }
        return localized(key, locale: locale)
    }

    /// `SOME_CHANNEL` → `some channel` (forward-compatible fallback).
    nonisolated static func prettify(_ raw: String) -> String {
        raw.split(separator: "_")
            .map { $0.lowercased() }
            .joined(separator: " ")
    }

    // MARK: - CU-33, amended by C2/E6 — curated channels speak German first

    /// The behaviour channel's display name. **For a curated channel the local
    /// German table wins; for everything else the server's `behaviourLabel`
    /// still does.** See ``channelLabel(serverLabel:channel:locale:)`` for why
    /// the CU-33 precedence is inverted for exactly that set.
    nonisolated static func behaviourLabel(for pair: DiscoveredCorrelation) -> String {
        channelLabel(serverLabel: pair.behaviourLabel, channel: pair.behaviour)
    }

    /// The outcome channel's display name — same precedence as
    /// ``behaviourLabel(for:)``.
    nonisolated static func outcomeLabel(for pair: DiscoveredCorrelation) -> String {
        channelLabel(serverLabel: pair.outcomeLabel, channel: pair.outcome)
    }

    /// Whether both sides of a pair have a name: the app's own, the one the
    /// server sent, or a mood factor or nutrient the app can frame.
    nonisolated static func isNameable(_ pair: DiscoveredCorrelation) -> Bool {
        isNameable(pair.behaviour, label: pair.behaviourLabel) && isNameable(pair.outcome, label: pair.outcomeLabel)
    }

    private nonisolated static func isNameable(_ channel: String, label: String?) -> Bool {
        if catalogKey(for: channel) != nil || ServerName.shown(own: nil, label: label) != nil { return true }
        guard channel.hasPrefix(nutrientPrefix) else { return channel.hasPrefix(factorPrefix) }
        return NutrientCode(rawValue: String(channel.dropFirst(nutrientPrefix.count))) ?? .unknown != .unknown
    }

    /// Resolves a channel's display name.
    ///
    /// **C2 / decision E6 (2026-08-23) — the CU-33 precedence is inverted for
    /// the curated set, and only for it.** CU-33 let the server's resolved label
    /// overrule the local table for two good reasons: it is the only thing that
    /// can name a channel the curated table has never heard of (a custom
    /// metric), and it is the wording the server's own `interpretation` prose
    /// uses, so headline and prose stayed in one voice.
    ///
    /// The first reason does not apply to the 17 curated channels — the app
    /// already owns their names, in German — and the second turned out to cost
    /// more than it bought: the server's label for a curated channel is an
    /// English token (`heart rate variability`), so the operator read English
    /// variable names in a German app and called them unusable. The local table
    /// therefore wins whenever ``channelKeys`` knows the channel.
    ///
    /// Everything outside that table keeps the server label unchanged. That
    /// boundary is load-bearing rather than cautious: a custom metric's name
    /// exists only server-side, the app has no translation for it and must not
    /// invent one, and its localization is the separately filed C2-Rest ask. An
    /// inversion applied one step wider would take away the only readable name
    /// those metrics have and make that ask incoherent.
    nonisolated static func channelLabel(
        serverLabel raw: String?,
        channel: String,
        locale: Locale = .current
    ) -> String {
        if catalogKey(for: channel) != nil {
            return label(for: channel, locale: locale)
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            // Factor, nutrient or an unknown id: the app's own frame.
            return label(for: channel, locale: locale)
        }
        if trimmed.lowercased() == "environment: daylight" {
            return localized("Daylight", locale: locale)
        }
        return trimmed
    }

    /// Resolves a string-catalog key with the requested locale embedded in the
    /// resource. `String(localized:locale:)` only applies the locale while
    /// formatting and can otherwise inherit the process language in tests.
    private nonisolated static func localized(_ key: String, locale: Locale) -> String {
        String(
            localized: LocalizedStringResource(
                String.LocalizationValue(key),
                locale: locale
            )
        )
    }

    /// A one-argument catalog template, resolved in `locale`.
    private nonisolated static func localizedFormat(_ key: String, _ argument: String, locale: Locale) -> String {
        String(format: localized(key, locale: locale), locale: locale, argument)
    }

    // MARK: - A row that looks pursuable is pursuable

    /// **C1 (walkthrough 2026-08-22: „es gibt weiterhin Einträge, denen man nicht
    /// weiter nachgehen kann")** — the Insights metric page a correlation channel
    /// drills into, or `nil` when the channel has no page of its own.
    ///
    /// „Navigable" is not a wish here, it is the router's own predicate.
    /// ``AppRouter/selectInsightsMetric(_:)`` lands on a real Insights page when
    /// `InsightsTabSlug.slug(forKind:)` resolves, and it special-cases `.mood`
    /// onto the Mood special page (b241 Fix 1 — mood rows are `MoodEntry`s, not
    /// `Measurement`s). Everything else degrades into the values table, which is
    /// a step sideways rather than a follow-up, so this table refuses to promise
    /// it: a channel is only listed when the tap lands where the pair's own claim
    /// can actually be examined.
    ///
    /// Deliberately narrower than ``scopeSource(forChannel:)``: the Coach can
    /// reason about a channel that has no page (mindful minutes, caffeine), a
    /// chevron cannot.
    nonisolated static func drillInKind(for channel: String) -> MetricKind? {
        guard let kind = drillInKinds[channel] else { return nil }
        guard kind == .mood || InsightsTabSlug.slug(forKind: kind) != nil else { return nil }
        return kind
    }

    /// Curated channel id → the metric page that explains it. Channels absent
    /// here have no page (`EXERCISE_MINUTES`, `STAND_HOURS`, `MINDFUL_MINUTES`,
    /// `CAFFEINE`, `ALCOHOL`, `WATER`) — and so does every custom metric, whose
    /// ids are not in the curated vocabulary at all.
    private nonisolated static let drillInKinds: [String: MetricKind] = [
        // M3: the keys the server sends.
        "ACTIVITY_STEPS": .steps,
        "WEIGHT": .weight,
        "HRV_RMSSD": .hrv,
        "BLOOD_PRESSURE_SYS": .bloodPressure,
        "BLOOD_PRESSURE_DIA": .bloodPressure,
        "BLOOD_GLUCOSE": .glucose,
        "PULSE": .pulse,
        "MOOD": .mood,
        "STEPS": .steps,
        "ACTIVE_ENERGY": .activeEnergy,
        "TIME_IN_DAYLIGHT": .timeInDaylight,
        "SLEEP_DURATION": .sleep,
        "SLEEP_EFFICIENCY": .sleepEfficiency,
        "RESTING_HEART_RATE": .restingHeartRate,
        "HEART_RATE_VARIABILITY": .hrv,
        "RESPIRATORY_RATE": .respiratoryRate,
        "BODY_MASS": .weight,
        "VO2_MAX": .vo2Max
    ]

    /// The distinct metric pages a pair can be pursued into, behaviour first,
    /// de-duplicated (a `SLEEP_DURATION × SLEEP_EFFICIENCY` pair must not offer
    /// the same page twice). Empty is a legitimate answer and is exactly why the
    /// detail shape below exists for every pair rather than only for these.
    nonisolated static func drillIns(for pair: DiscoveredCorrelation) -> [MetricKind] {
        var kinds: [MetricKind] = []
        for channel in [pair.behaviour, pair.outcome] {
            guard let kind = drillInKind(for: channel), !kinds.contains(kind) else { continue }
            kinds.append(kind)
        }
        return kinds
    }

    /// Collapse a discovered pair's two channel ids into a
    /// Coach launch scope spanning both, when at least the behaviour maps to a
    /// known scope source. Returns `nil` when neither channel maps (the Coach then
    /// opens against the default all-source snapshot rather than an empty scope).
    nonisolated static func launchScope(for pair: DiscoveredCorrelation) -> CoachLaunchScope? {
        let sources = [pair.behaviour, pair.outcome].compactMap(scopeSource(forChannel:))
        guard let primary = sources.first else { return nil }
        return CoachLaunchScope(metric: primary, also: Array(sources.dropFirst()))
    }

    /// Maps a server correlation channel id (`STEPS`, `MOOD`, …) to the Coach
    /// scope source token. `nil` for a channel the snapshot has no source for.
    nonisolated static func scopeSource(forChannel channel: String) -> CoachScopeSource? {
        scopeSources[channel]
    }

    /// Channel id → Coach scope source. M3: the server's keys beside the
    /// app's earlier ones.
    private nonisolated static let scopeSources: [String: CoachScopeSource] = [
        "MOOD": .mood,
        "STEPS": .steps,
        "ACTIVITY_STEPS": .steps,
        "WEIGHT": .weight,
        "HRV_RMSSD": .hrv,
        "BLOOD_PRESSURE_SYS": .bp,
        "BLOOD_PRESSURE_DIA": .bp,
        "BLOOD_GLUCOSE": .glucose,
        "PULSE": .pulse,
        "MEDICATION_COMPLIANCE": .compliance,
        "ACTIVE_ENERGY": .activeEnergy,
        "TIME_IN_DAYLIGHT": .daylight,
        "SLEEP_DURATION": .sleep,
        "SLEEP_EFFICIENCY": .sleep,
        "RESTING_HEART_RATE": .restingHR,
        "HEART_RATE_VARIABILITY": .hrv,
        "RESPIRATORY_RATE": .respiratoryRate,
        "BODY_MASS": .weight,
        "VO2_MAX": .vo2Max
    ]
}
