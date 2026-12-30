import Foundation

/// **Pure presentation model for the wellness-score rings + detail sheet.**
///
/// Maps a server `DerivedMetricDTO` onto the inputs `HLScoreRing` + the score
/// cards + the detail sheet need, WITHOUT any view dependency, so the
/// archetype/fraction/band/contributor resolution is unit-testable off the main
/// actor. Every field derives from the server envelope; nothing is
/// fabricated. The confidence gate is explicit (``isInsufficient``).
enum WellnessScorePresentation {
    /// The render archetype for a derived metric — picks the ring shape + which
    /// detail layout the sheet uses.
    enum Archetype: Equatable {
        /// 0–100 quality score with a full ring + contributor breakdown
        /// (READINESS, SLEEP_SCORE).
        case scoreWithBreakdown
        /// 0–100 quality score, provenance-only (no sub-breakdown):
        /// STRAIN / RECOVERY / STRESS.
        case scoreProvenanceOnly
        /// VO₂max spectrum position → open-bottom gauge (FITNESS_AGE).
        case fitnessGauge
        /// Honest deviation COUNT — "Signale des Tages" (COINCIDENT_DEVIATION).
        /// Rendered as a count/summary, never a ring.
        case deviationCount
        /// Re-frame / band metrics that stay text cards on the overview
        /// (VASCULAR_AGE_DELTA, HRV_BALANCE) — not ring-promoted in I-2.
        case textReframe

        nonisolated static func resolve(metric: String) -> Archetype {
            switch metric {
            case "READINESS", "SLEEP_SCORE": .scoreWithBreakdown
            case "STRAIN_SCORE", "RECOVERY_SCORE", "STRESS_SCORE": .scoreProvenanceOnly
            case "FITNESS_AGE": .fitnessGauge
            case "COINCIDENT_DEVIATION": .deviationCount
            default: .textReframe
            }
        }

        /// Issue-2 — the five derived-score ids that carry a per-score
        /// `assessment` ("Einschätzung"), mirroring the server's
        /// `ASSESSABLE_DERIVED_SCORES`
        /// (`src/lib/insights/derived/derived-assessment.ts`). Used to skip the
        /// single-route assessment re-read for non-assessable metrics (gauge /
        /// count / re-frames never carry one).
        nonisolated static func isAssessable(_ metric: String) -> Bool {
            ["READINESS", "SLEEP_SCORE", "RECOVERY_SCORE", "STRAIN_SCORE", "STRESS_SCORE"].contains(metric)
        }
    }

    /// `true` when the server returned `insufficient` (or a non-ok status) for a
    /// metric — the calm "noch nicht genug Daten" gate, NOT a fabricated score.
    nonisolated static func isInsufficient(_ dto: DerivedMetricDTO) -> Bool {
        !dto.isOK || dto.value == nil
    }

    /// **v1.27.5 — DTO-aware archetype resolution.**
    ///
    /// RECOVERY_SCORE now carries an optional readiness-blend `components[]`
    /// breakdown (server v1.27.5; the COMPUTED recovery proxy IS the persisted
    /// readiness blend). When those contributors are present it renders the SAME
    /// factor-breakdown UI as READINESS / SLEEP_SCORE (`.scoreWithBreakdown`);
    /// when ABSENT — a watch-native recovery, which has no sub-scores — it stays
    /// provenance-only, so the source line ("your WHOOP recovery") shows instead
    /// of an empty breakdown. Every other metric keeps its static archetype.
    ///
    /// Pure (off-main-actor testable) so the promote-when-present /
    /// hide-when-absent gate is locked without a SwiftUI host.
    nonisolated static func archetype(for dto: DerivedMetricDTO) -> Archetype {
        let base = Archetype.resolve(metric: dto.metric)
        if dto.metric == "RECOVERY_SCORE", !rankedContributors(dto).isEmpty {
            return .scoreWithBreakdown
        }
        return base
    }

    /// **A WHOOP recovery on a server before `insights.score-origin`.**
    ///
    /// Read only by ``originBeforeContract(_:)``: a server with the key says
    /// whose number a recovery is in `value.origin` and `value.deviceSource`,
    /// and nothing is inferred there. Before the key the only hint was a
    /// WHOOP marker in `provenance.inputs`, matched case-insensitively; a
    /// payload without it reads as the computed proxy, never misattributed.
    nonisolated static func isWhoopNativeRecovery(_ dto: DerivedMetricDTO) -> Bool {
        guard dto.metric == "RECOVERY_SCORE" else { return false }
        return dto.provenance.inputs.contains { $0.uppercased().contains("WHOOP") }
    }

    /// The 0…1 ring fill for a 0–100 composite score, or `nil` when there is no
    /// score (re-frames / counts). Clamped, never extrapolated.
    nonisolated static func ringFraction(_ dto: DerivedMetricDTO) -> Double? {
        guard !isStale(dto), let score = dto.value?.score else { return nil }
        return max(0, min(1, score / 100))
    }

    /// The 0…1 cap-dot position for the Cardio-Fitness (FITNESS_AGE) open-bottom
    /// gauge: places the real VO₂max within its server reference band so the
    /// needle reads "above"/"below" by position past the ticks. HONEST: with no
    /// VO₂max OR no reference band there is no defensible placement, so the cap
    /// sits mid-arc (0.5) while the value text still shows the real number (or
    /// "—"). Single source so the overview card AND the detail-sheet hero render
    /// the SAME position.
    nonisolated static func fitnessGaugeFraction(_ dto: DerivedMetricDTO) -> Double {
        guard let vo2 = dto.value?.vo2Max, let band = dto.value?.referenceBand else { return 0.5 }
        let span = max(0.0001, band.high - band.low)
        // Map [low−span/2 … high+span/2] → 0…1 so the band sits in the middle
        // third and "above"/"below" read by cap position past the ticks.
        let lo = band.low - span / 2
        let hi = band.high + span / 2
        return max(0, min(1, (vo2 - lo) / (hi - lo)))
    }

    /// The 0…1 ring fill for the HRV-balance band ring. HRV balance
    /// carries NO 0–100 score, only a server band (`low` / `balanced` /
    /// `unbalanced`); the ring fill positions that band on the arc so "balanced"
    /// reads as a comfortable centred fill, `low`/`unbalanced` as off-centre.
    /// HONEST: the band is the server's own, never reinterpreted; the fraction is
    /// purely a visual placement of that band. `nil` ⇒ no band (calm gate).
    nonisolated static func hrvBalanceFraction(_ dto: DerivedMetricDTO) -> Double? {
        switch dto.value?.band {
        case "balanced": 0.66
        case "unbalanced": 0.9
        case "low": 0.33
        default: nil
        }
    }

    /// The SHORT centre word for the HRV-balance ring. Kept terse so
    /// it fits the ring centre at the big metric font without truncating ("Even" /
    /// "High" / "Low"); the full band sentence is on the detail sheet + a11y. The
    /// short word maps the server band, never reinterprets it. `nil` ⇒ no band.
    nonisolated static func hrvBalanceValueText(_ dto: DerivedMetricDTO) -> String? {
        switch dto.value?.band {
        case "balanced": String(localized: "hrvBalance.short.balanced")
        case "unbalanced": String(localized: "hrvBalance.short.high")
        case "low": String(localized: "hrvBalance.short.low")
        default: nil
        }
    }

    /// The 0…1 ring fill for the vascular-age years-delta ring,
    /// mirroring the Cardio-Fitness placement: a delta of 0 sits mid-arc, younger
    /// (negative) below, older (positive) above, with ±15 yr mapped to the arc
    /// ends so the fill reads the direction at a glance. HONEST: the delta is the
    /// server's own; the fraction is purely visual placement. Mid-arc (0.5) when
    /// the server carries no delta.
    nonisolated static func vascularDeltaFraction(_ dto: DerivedMetricDTO) -> Double {
        guard let years = dto.value?.deltaYears else { return 0.5 }
        // Younger arteries (negative delta) → fuller ring (toward 1); older →
        // lower fill. ±15 yr spans the arc; clamped beyond.
        let span = 15.0
        return max(0, min(1, 0.5 - years / (2 * span)))
    }

    /// What a score's ring shows: the server band, and only the server band.
    /// A score without enough data shows the empty ring, one that is not
    /// about today (``isStale(_:)``) the same track, spoken "not from
    /// today"; a score the server sent no band for the neutral one. The app sets no thresholds of its own:
    /// stress and strain read the other way round, and a vendor's number
    /// keeps the vendor's band, which only the server knows (server 1.50
    /// band rule).
    nonisolated static func ringTone(_ dto: DerivedMetricDTO) -> HLScoreRingTone {
        .resolve(serverBand: dto.value?.band, hasValue: !isInsufficient(dto), isFromToday: !isStale(dto))
    }

    /// `true` for a load (stress, strain): the server bands it the other way
    /// round, and its band word reads low to high.
    nonisolated static func isLoad(_ dto: DerivedMetricDTO) -> Bool {
        InsightsScoreCardsBlock.estimateIDs.contains(dto.metric)
    }

    /// `true` when the server says the score rests on an earlier day
    /// (`fresh == false`, server 1.50 `ReadinessValue`, and for the sleep
    /// score `SleepScoreValue`: not the night that ended this morning). Such a score is no
    /// statement about today: the ring shows its empty face, without number
    /// and band, there is no assessment, and only ``lastOnText(_:calendar:language:)``
    /// names the number with its day. A server without the field (1.49)
    /// reads as before.
    nonisolated static func isStale(_ dto: DerivedMetricDTO) -> Bool {
        dto.value?.fresh == false
    }

    /// The line under a stale score's ring, "Zuletzt 81 am 24.11." /
    /// "Last 81 on Nov 24", or `nil` for a score about today, a server
    /// without the field, or a day key it cannot read.
    nonisolated static func lastOnText(
        _ dto: DerivedMetricDTO,
        calendar: Calendar = .current,
        language: AppLanguage = .current
    ) -> String? {
        guard isStale(dto),
              let score = dto.value?.score,
              let day = dto.value?.restsOnDay.flatMap({ shortDayText($0, calendar: calendar, language: language) }) else { return nil }
        return String(localized: "insights.score.lastOn \(String(Int(score.rounded()))) \(day)")
    }

    /// The heading over a stale score's contributor rows, "Werte vom 24.11."
    /// / "Values from Nov 24", so the rows read as that day's and never as
    /// today's. `nil` for a score about today or a day key it cannot read;
    /// the sheet then keeps its usual heading.
    nonisolated static func contributorsHeading(
        _ dto: DerivedMetricDTO,
        calendar: Calendar = .current,
        language: AppLanguage = .current
    ) -> String? {
        guard isStale(dto),
              let day = dto.value?.restsOnDay.flatMap({ shortDayText($0, calendar: calendar, language: language) }) else { return nil }
        return String(localized: "insights.score.valuesFrom \(day)")
    }

    /// A `YYYY-MM-DD` day as the language's short day without a year
    /// ("24.11.", "Nov 24"), read as a calendar day (no zone shift).
    nonisolated static func shortDayText(_ dayKey: String, calendar: Calendar, language: AppLanguage) -> String? {
        guard let date = TimelineRepository.date(fromDayKey: dayKey, calendar: calendar) else { return nil }
        return HLDateFormat.shortDayMonth(date, language: language, calendar: calendar)
    }

    /// The big centre value text for a score ring ("84"), or `nil`. A stale
    /// score has none: its number is named only in ``lastOnText(_:calendar:language:)``.
    nonisolated static func scoreValueText(_ dto: DerivedMetricDTO) -> String? {
        guard !isStale(dto) else { return nil }
        return dto.value?.score.map { "\(Int($0.rounded()))" }
    }

    /// The ranked contributor rows for a `scoreWithBreakdown` metric, ordered
    /// present-first then by descending effective weight (web `rankByImpact`).
    /// Empty for the no-breakdown archetypes. A part without a name, neither
    /// here nor from the server, has no row (``unnamedShare(_:)``).
    nonisolated static func rankedContributors(_ dto: DerivedMetricDTO) -> [Contributor] {
        guard let raw = dto.value?.contributors else { return [] }
        let nights = dto.value?.rhythmNights
        let minimum = dto.value?.rhythmMinNights
        return raw
            .compactMap { row -> Contributor? in
                guard Contributor.name(row.key, label: row.label) != nil else { return nil }
                if row.value != nil {
                    return Contributor(key: row.key, value: row.value, weight: row.weight, serverLabel: row.label)
                }
                // Honest-only: a null contributor the server gives
                // no reason for stays hidden, so no empty "—" row shows.
                // A withheld sleep sub-score whose `gap` the server
                // names keeps its row and says why, in place of its weight.
                guard let reason = SleepScoreGap(rawValue: row.gap ?? "")?.reasonLine(nights: nights, minimum: minimum) else {
                    return nil
                }
                return Contributor(key: row.key, value: nil, weight: row.weight, gapReason: reason, serverLabel: row.label)
            }
            .sorted { lhs, rhs in
                // Present first (web `rankByImpact`), then by effective weight.
                if (lhs.value != nil) != (rhs.value != nil) { return lhs.value != nil }
                return lhs.weight > rhs.weight
            }
    }

    /// The share of a score that has no row: a part the server held back or
    /// one nobody named. The weights are the true ones, so the shown rows then
    /// add up to less than a whole. `nil` below one percent, and for a score
    /// whose parts carry no share at all.
    nonisolated static func unnamedShare(_ dto: DerivedMetricDTO) -> Double? {
        unnamedShare((dto.value?.contributors ?? []).filter { Contributor.name($0.key, label: $0.label) != nil }.map(\.weight))
    }

    nonisolated static func unnamedShare(_ weights: [Double]) -> Double? {
        let named = weights.reduce(0, +)
        return named > 0 && named < 0.99 ? 1 - named : nil
    }

    // MARK: - Contributor row model

    /// One ranked contributor row, view-ready: localized label, 0…1 ring
    /// fraction (or nil = no data), and the deep-nav `MetricKind` (nil when no
    /// chartable metric page exists, e.g. mood / sleep sub-scores).
    struct Contributor: Equatable, Identifiable {
        let key: String
        let value: Double?
        let weight: Double
        /// Why a withheld sub-score has no value, shown in its row
        /// instead of the weight. `nil` on every scored row.
        var gapReason: String?
        /// The part's name as the server sent it, for a key the app cannot name.
        var serverLabel: String?
        var id: String {
            key
        }

        /// 0…1 ring fill for the compact contributor dot, or `nil` (no data).
        var fraction: Double? {
            value.map { max(0, min(1, $0 / 100)) }
        }

        /// Localized contributor label. A contributor without one never
        /// reaches a row (``WellnessScorePresentation/rankedContributors(_:)``).
        var label: String {
            Self.name(key, label: serverLabel) ?? ""
        }

        /// The name of a part: the app's own, else the server's, else `nil`.
        static func name(_ key: String, label: String?) -> String? {
            ServerName.shown(own: ownName(key), label: label)
        }

        /// The app's names (READINESS, SLEEP_SCORE and strain keys).
        private static func ownName(_ key: String) -> String? {
            switch key {
            // READINESS components.
            case "rhr": String(localized: "Resting heart rate")
            case "hrv": String(localized: "Heart rate variability")
            case "sleep": String(localized: "Sleep")
            case "respiratory": String(localized: "Respiratory rate")
            case "mood": String(localized: "Mood")
            // SLEEP_SCORE sub-scores.
            case "sufficiency": String(localized: "Duration")
            case "efficiency": String(localized: "Efficiency")
            case "consistency": String(localized: "Consistency")
            case "timing": String(localized: "Timing")
            case "composition": String(localized: "Stages")
            default: nightPartName(key)
            }
        }

        /// The parts of server 1.51 (``ServerFeatureKey/readinessNightParts``).
        private static func nightPartName(_ key: String) -> String? {
            switch key {
            case "load": String(localized: "workouts.summary.measure.load")
            case "sleepDebt": String(localized: "Sleep debt")
            case "temperature": String(localized: "records.metric.bodyTemperature")
            case "spo2": String(localized: "Blood oxygen")
            case "effort": String(localized: "measurements.shortTypePhysicalEffort")
            default: nil
            }
        }

        /// The chartable metric page this contributor deep-navigates into, or
        /// `nil` for keys without an `InsightsMetricScreen` (sleep sub-scores,
        /// mood — mood is a special page reached differently).
        var deepNavKind: MetricKind? {
            switch key {
            case "rhr": .restingHeartRate
            case "hrv": .hrv
            case "sleep": .sleep
            case "respiratory": .respiratoryRate
            case "sleepDebt": .sleep
            case "spo2": .spo2
            default: nil
            }
        }

        /// The value read-out ("82"), empty for a withheld sub-score (its row
        /// says why instead). Mono, never fabricated.
        var valueText: String {
            value.map { "\(Int($0.rounded()))" } ?? ""
        }
    }

    // MARK: - Deviation count ("Signale des Tages")

    /// The honest deviation-count summary for COINCIDENT_DEVIATION — a COUNT of
    /// vitals outside their personal band today, never a score, never a cause.
    struct DeviationSummary: Equatable {
        /// `true` when ≥2 vitals are outside band (the flag fired).
        let fired: Bool
        /// The out-of-band vital `MeasurementType`s (UPPER_SNAKE) — the
        /// contributing factors listed without ever naming a cause.
        let contributing: [String]
        /// Total banded vitals checked today.
        let checked: Int
        /// N8: an active illness explains the deviations.
        var illnessExplained = false

        var contributingCount: Int {
            contributing.count
        }
    }

    /// Resolve the deviation summary from a COINCIDENT_DEVIATION envelope.
    nonisolated static func deviationSummary(_ dto: DerivedMetricDTO) -> DeviationSummary? {
        guard dto.metric == "COINCIDENT_DEVIATION", let value = dto.value else { return nil }
        return DeviationSummary(
            fired: value.fired ?? false,
            contributing: (value.contributing ?? []).map(\.type),
            checked: (value.vitals ?? []).count,
            illnessExplained: value.illnessExplained ?? false
        )
    }

    /// **v0.14.8 Item-3 — the single "Signale des Tages" show predicate.**
    ///
    /// `deviationSummary` resolves to a non-nil summary even for the CALM state
    /// (`fired == false` / zero contributing vitals — the "all within range"
    /// sentence), so the section must NOT show on that. The whole section
    /// (heading + card + spacing) shows ONLY when a signal FIRED with ≥1
    /// contributing vital. Both SwiftUI call sites (the inline copy in
    /// ``InsightsScoreCardsBlock`` and the hoisted ``InsightsSignalsOfTheDaySection``)
    /// AND the unit test read THIS one predicate, so the gate can't drift in one
    /// place and not the other (the M4 divergence risk). Pure (off-main-actor
    /// testable) — no SwiftUI host needed.
    nonisolated static func showsSignalsSection(_ summary: DeviationSummary?) -> Bool {
        guard let summary else { return false }
        return summary.fired && summary.contributingCount > 0
    }
}
