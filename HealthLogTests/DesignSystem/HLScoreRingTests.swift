@testable import HealthLog
import Testing

/// Locks the pure presentation contracts behind the monochrome
/// `HLScoreRing` + the wellness-score cards / detail sheet: the server band →
/// signal mapping, the confidence gate, the contributor ranking, and the
/// contributor → metric deep-nav mapping. All exercised off the main actor (no
/// SwiftUI host) — only the pure `static`/`nonisolated` resolvers are touched.
@Suite("HLScoreRing — band / tone + wellness presentation")
struct HLScoreRingTests {
    // MARK: - Server band → ring tone

    @Test("band string → band (server band is authoritative)")
    func bandStringMapping() {
        #expect(HLScoreBand(serverBand: "green") == .good)
        #expect(HLScoreBand(serverBand: "yellow") == .fair)
        #expect(HLScoreBand(serverBand: "red") == .low)
        #expect(HLScoreBand(serverBand: "GREEN") == .good)
        // Unknown / non-composite band → no fabricated band: the ring is neutral.
        #expect(HLScoreBand(serverBand: "balanced") == nil)
        #expect(HLScoreBand(serverBand: nil) == nil)
        #expect(HLScoreRingTone.resolve(serverBand: "balanced", hasValue: true) == .neutral)
        #expect(HLScoreRingTone.resolve(serverBand: nil, hasValue: true) == .neutral)
        #expect(HLScoreRingTone.resolve(serverBand: "red", hasValue: true) == .band(.low))
        // Without a value the ring is empty, whatever band came along.
        #expect(HLScoreRingTone.resolve(serverBand: "green", hasValue: false) == .empty)
        #expect(HLScoreRingTone.resolve(serverBand: "green", hasValue: false, isFromToday: false) == .empty)
        // A value that rests on an earlier day shows the track alone and carries no band.
        #expect(HLScoreRingTone.resolve(serverBand: "green", hasValue: true, isFromToday: false) == .notToday)
        #expect(HLScoreRingTone.notToday.band == nil)
        #expect(HLScoreRingTone.notToday.showsTrackOnly)
        #expect(HLScoreRingTone.empty.showsTrackOnly)
        #expect(!HLScoreRingTone.neutral.showsTrackOnly)
        #expect(!HLScoreRingTone.band(.low).showsTrackOnly)
    }

    // MARK: - Composed VoiceOver value (a11y P1+P2)

    @Test("a11y value — composes value + word under it (not bare \"84\")")
    func composedAccessibilityValue() {
        let composed = HLScoreRing.composedAccessibilityValue(value: "84", label: "Ready", fraction: 0.84)
        #expect(composed == "84, Ready")
    }

    @Test("a11y value — graceful when only some parts present")
    func composedAccessibilityValuePartial() {
        // Value only (compact / no word) → just the value.
        #expect(HLScoreRing.composedAccessibilityValue(value: "42", label: nil, fraction: 0.42) == "42")
        // Nothing at all → percentage fallback (compact contributor dots).
        // Locale-agnostic: the resolved fallback must contain the number.
        let fallback = HLScoreRing.composedAccessibilityValue(value: nil, label: nil, fraction: 0.6)
        #expect(fallback.contains("60"))
    }

    // MARK: - Test fixtures

    private static func cov() -> DerivedMetricDTO.Coverage {
        .init(requiredInputs: 5, presentInputs: 4, historyDays: 21, missing: [])
    }

    private static func prov() -> DerivedMetricDTO.Provenance {
        .init(inputs: ["RESTING_HEART_RATE"], source: "DAY", windowDays: 30, computedAt: .now)
    }

    private static func dto(metric: String, value: DerivedMetricDTO.Value?, status: String = "ok") -> DerivedMetricDTO {
        DerivedMetricDTO(
            metric: metric, status: status, value: value,
            coverage: cov(), confidence: value == nil ? nil : .init(score: 78, band: "high"),
            provenance: prov(), reason: value == nil ? "insufficient_components" : nil
        )
    }

    // MARK: - WellnessScorePresentation — archetype + gate

    @Test("archetype — score/gauge/count/reframe resolution")
    func archetypeResolution() {
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "READINESS") == .scoreWithBreakdown)
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "SLEEP_SCORE") == .scoreWithBreakdown)
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "STRAIN_SCORE") == .scoreProvenanceOnly)
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "FITNESS_AGE") == .fitnessGauge)
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "COINCIDENT_DEVIATION") == .deviationCount)
        #expect(WellnessScorePresentation.Archetype.resolve(metric: "HRV_BALANCE") == .textReframe)
    }

    @Test("confidence gate — insufficient arm is honestly gated (no fake score)")
    func confidenceGate() {
        let insufficient = Self.dto(metric: "READINESS", value: nil, status: "insufficient")
        #expect(WellnessScorePresentation.isInsufficient(insufficient))
        // No score / fraction / signal fabricated for the gated arm.
        #expect(WellnessScorePresentation.ringFraction(insufficient) == nil)
        #expect(WellnessScorePresentation.scoreValueText(insufficient) == nil)
        #expect(WellnessScorePresentation.ringTone(insufficient) == .empty)

        // An ok-with-value arm is NOT gated.
        let ok = Self.dto(metric: "READINESS", value: .init(score: 82, band: "green"))
        #expect(!WellnessScorePresentation.isInsufficient(ok))
        #expect(WellnessScorePresentation.ringFraction(ok) == 0.82)
        #expect(WellnessScorePresentation.scoreValueText(ok) == "82")
        #expect(WellnessScorePresentation.ringTone(ok) == .band(.good))
    }

    // MARK: - Cardio-Fitness gauge fraction (H1 — real needle position)

    @Test("fitness gauge fraction — VO₂max placed within reference band, real position")
    func fitnessGaugeFraction() {
        // band low 35 / high 45 → span 10 → mapped window [30 … 50].
        // A VO₂max at the band centre (40) lands mid-arc.
        let centre = Self.dto(
            metric: "FITNESS_AGE",
            value: .init(vo2Max: 40, referenceBand: .init(low: 35, high: 45))
        )
        #expect(WellnessScorePresentation.fitnessGaugeFraction(centre) == 0.5)

        // At the window floor (30) → 0; at the ceiling (50) → 1; clamped beyond.
        let low = Self.dto(metric: "FITNESS_AGE", value: .init(vo2Max: 30, referenceBand: .init(low: 35, high: 45)))
        let high = Self.dto(metric: "FITNESS_AGE", value: .init(vo2Max: 50, referenceBand: .init(low: 35, high: 45)))
        let way = Self.dto(metric: "FITNESS_AGE", value: .init(vo2Max: 80, referenceBand: .init(low: 35, high: 45)))
        #expect(WellnessScorePresentation.fitnessGaugeFraction(low) == 0.0)
        #expect(WellnessScorePresentation.fitnessGaugeFraction(high) == 1.0)
        #expect(WellnessScorePresentation.fitnessGaugeFraction(way) == 1.0)

        // A real value above the band centre reads ABOVE mid-arc (the needle MOVES).
        let above = Self.dto(metric: "FITNESS_AGE", value: .init(vo2Max: 44, referenceBand: .init(low: 35, high: 45)))
        #expect(WellnessScorePresentation.fitnessGaugeFraction(above) > 0.5)
    }

    @Test("fitness gauge fraction — honest mid-arc when no VO₂max or no band")
    func fitnessGaugeFractionHonestGate() {
        // No reference band → no defensible placement → mid-arc (0.5).
        let noBand = Self.dto(metric: "FITNESS_AGE", value: .init(vo2Max: 42))
        #expect(WellnessScorePresentation.fitnessGaugeFraction(noBand) == 0.5)
        // No VO₂max → mid-arc (0.5), value text shows "—" elsewhere.
        let noVo2 = Self.dto(metric: "FITNESS_AGE", value: .init(referenceBand: .init(low: 35, high: 45)))
        #expect(WellnessScorePresentation.fitnessGaugeFraction(noVo2) == 0.5)
    }

    // MARK: - Contributor ranking + deep-nav

    @Test("contributors — null-value rows hidden (F4), present rows by descending weight")
    func contributorRanking() {
        let value = DerivedMetricDTO.Value(
            score: 78, band: "green",
            components: [
                .init(key: "respiratory", value: nil, weight: 0), // v0.14.3 F4 → hidden
                .init(key: "mood", value: 66, weight: 0.13),
                .init(key: "rhr", value: 90, weight: 0.29),
                .init(key: "hrv", value: 71, weight: 0.29)
            ]
        )
        let ranked = WellnessScorePresentation.rankedContributors(Self.dto(metric: "READINESS", value: value))
        // The null-value contributor ("respiratory") is dropped, so no
        // empty "—" row shows; only present rows remain, ordered by descending weight.
        #expect(ranked.count == 3)
        #expect(ranked.allSatisfy { $0.value != nil })
        #expect(!ranked.contains { $0.key == "respiratory" })
        #expect(ranked.map(\.key) == ["rhr", "hrv", "mood"])
    }

    @Test("contributor deep-nav — readiness keys map to chartable metric kinds")
    func contributorDeepNav() {
        func nav(_ key: String) -> MetricKind? {
            WellnessScorePresentation.Contributor(key: key, value: 80, weight: 0.25).deepNavKind
        }
        #expect(nav("rhr") == .restingHeartRate)
        #expect(nav("hrv") == .hrv)
        #expect(nav("sleep") == .sleep)
        #expect(nav("respiratory") == .respiratoryRate)
        // mood has no chartable InsightsMetricScreen → no deep-nav (special page).
        #expect(nav("mood") == nil)
        // sleep sub-scores are not chartable metrics on their own.
        #expect(nav("sufficiency") == nil)
    }

    @Test("contributor fraction — derived honestly from the value")
    func contributorFraction() {
        let present = WellnessScorePresentation.Contributor(key: "rhr", value: 90, weight: 0.29)
        #expect(present.fraction == 0.90)
        let missing = WellnessScorePresentation.Contributor(key: "respiratory", value: nil, weight: 0)
        #expect(missing.fraction == nil)
    }

    // MARK: - Issue-1 — empty score cards are hidden (no creepy black card)

    @Test("renderable score gate — only an ok arm WITH a value renders a tile")
    func renderableScoreGate() {
        // An `ok` arm with a real value → renders.
        let ok = Self.dto(metric: "READINESS", value: .init(score: 80, band: "green"))
        #expect(InsightsScoreCardsBlock.isRenderableScore(ok))

        // The `insufficient` arm (no value) → HIDDEN (was the black "—" card).
        let insufficient = Self.dto(metric: "READINESS", value: nil, status: "insufficient")
        #expect(!InsightsScoreCardsBlock.isRenderableScore(insufficient))

        // An `ok` status but nil value (defensive) → still hidden.
        let okNoValue = Self.dto(metric: "READINESS", value: nil, status: "ok")
        #expect(!InsightsScoreCardsBlock.isRenderableScore(okNoValue))

        // Absent DTO → hidden.
        #expect(!InsightsScoreCardsBlock.isRenderableScore(nil))
    }

    // MARK: - Issue-2 — per-score assessment (Einschätzung) is assessable set

    @Test("assessable scores — the five derived-score ids carry an Einschätzung")
    func assessableScores() {
        for id in ["READINESS", "SLEEP_SCORE", "RECOVERY_SCORE", "STRAIN_SCORE", "STRESS_SCORE"] {
            #expect(WellnessScorePresentation.Archetype.isAssessable(id))
        }
        // Gauge / count / re-frames never carry a per-score assessment.
        #expect(!WellnessScorePresentation.Archetype.isAssessable("FITNESS_AGE"))
        #expect(!WellnessScorePresentation.Archetype.isAssessable("COINCIDENT_DEVIATION"))
        #expect(!WellnessScorePresentation.Archetype.isAssessable("HRV_BALANCE"))
        #expect(!WellnessScorePresentation.Archetype.isAssessable("VASCULAR_AGE_DELTA"))
    }

    // MARK: - Issue-3 — centre value scales down only for 3 digits

    @Test("centre value scale floor — fits \"100\" on one line, leaves 2-digit room")
    func centreValueScaleFloor() {
        // The floor must be small enough that a 3-digit number ("100", 3 chars)
        // fits where a 2-digit one ("84", 2 chars) sat: 2/3 ≈ 0.667 is the exact
        // width ratio, so the floor must be ≤ that. It must not be so low that
        // numbers vanish — keep it well above 0.
        #expect(HLScoreRing.centreValueScaleFloor <= 0.667)
        #expect(HLScoreRing.centreValueScaleFloor > 0.4)
    }

    // MARK: - Deviation summary (Signale des Tages)

    @Test("deviation summary — only resolves for COINCIDENT_DEVIATION")
    func deviationSummaryGuard() {
        let notDeviation = Self.dto(metric: "READINESS", value: .init(score: 80, band: "green"))
        #expect(WellnessScorePresentation.deviationSummary(notDeviation) == nil)

        let value = DerivedMetricDTO.Value(
            fired: true,
            vitals: [
                .init(type: "RESTING_HEART_RATE", value: 72, center: 60, low: 54, high: 66, outside: true, direction: "above"),
                .init(type: "OXYGEN_SATURATION", value: 97, center: 97, low: 95, high: 99, outside: false, direction: "in")
            ],
            contributing: [
                .init(type: "RESTING_HEART_RATE", value: 72, center: 60, low: 54, high: 66, outside: true, direction: "above")
            ]
        )
        let summary = WellnessScorePresentation.deviationSummary(Self.dto(metric: "COINCIDENT_DEVIATION", value: value))
        #expect(summary?.fired == true)
        #expect(summary?.contributingCount == 1)
        #expect(summary?.checked == 2)
    }

    /// v0.14.8 Item-3 — "Signals of the day" must hide the WHOLE section
    /// when there are no signals. A calm "all within range" envelope resolves to a
    /// non-nil summary with `fired == false` / zero contributing, so it must NOT
    /// satisfy the guard (no dangling heading). This delegates to the PRODUCTION
    /// predicate (`WellnessScorePresentation.showsSignalsSection`) both SwiftUI call
    /// sites use, so the test binds to the live gate and can't silently pass while
    /// the view drifts — the M4 divergence guard.
    private static func sectionShows(_ summary: WellnessScorePresentation.DeviationSummary?) -> Bool {
        WellnessScorePresentation.showsSignalsSection(summary)
    }

    @Test("signals section guard — calm/no-fired summary fails the show condition")
    func signalsSectionHideWhenEmpty() {
        // No signals fired today, nothing outside band → calm state.
        let calm = DerivedMetricDTO.Value(
            fired: false,
            vitals: [
                .init(type: "RESTING_HEART_RATE", value: 60, center: 60, low: 54, high: 66, outside: false, direction: "in")
            ],
            contributing: []
        )
        let calmSummary = WellnessScorePresentation.deviationSummary(Self.dto(metric: "COINCIDENT_DEVIATION", value: calm))
        // The summary still resolves (so the OLD guard would have shown it)…
        #expect(calmSummary != nil)
        // …but the NEW section guard is false → the whole section is omitted.
        #expect(Self.sectionShows(calmSummary) == false)

        // A fired summary with a contributing vital DOES satisfy the guard.
        let fired = DerivedMetricDTO.Value(
            fired: true,
            vitals: [
                .init(type: "RESTING_HEART_RATE", value: 80, center: 60, low: 54, high: 66, outside: true, direction: "above")
            ],
            contributing: [
                .init(type: "RESTING_HEART_RATE", value: 80, center: 60, low: 54, high: 66, outside: true, direction: "above")
            ]
        )
        let firedSummary = WellnessScorePresentation.deviationSummary(Self.dto(metric: "COINCIDENT_DEVIATION", value: fired))
        #expect(Self.sectionShows(firedSummary))
    }
}
