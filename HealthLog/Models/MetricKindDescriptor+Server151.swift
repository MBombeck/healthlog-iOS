import Foundation
import SwiftUI

// Server 1.51 (migration 0665): five new `MeasurementType` values the app shows
// but never collects. Withings Body Scan sends the water split and the Nerve
// Response Score, Garmin the daily moderate and vigorous intensity minutes.
// Titles are the web glossary's names (`metric.extracellularWater` and its
// siblings), units the server's `unit-map.ts` (kg, score, minutes), decimals
// its `display-transform.ts` (water like body mass, minutes whole). The server
// gives none of them a direction, so none gets a trend colour.

extension MetricKindDescriptor {
    static let server151Descriptors: [MetricKindDescriptor] = [
        .init(
            kind: .extracellularWater,
            sfSymbol: "drop",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Extracellular water", comment: "Metric title — server type EXTRACELLULAR_WATER"),
            unitLabel: LocalizedStringResource("kg", comment: "Unit — kilograms"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .intracellularWater,
            sfSymbol: "drop",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Intracellular water", comment: "Metric title — server type INTRACELLULAR_WATER"),
            unitLabel: LocalizedStringResource("kg", comment: "Unit — kilograms"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .nerveResponseScore,
            sfSymbol: "waveform.path",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Nerve response score", comment: "Metric title — server type NERVE_RESPONSE_SCORE"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .moderateActivityMinutes,
            sfSymbol: "figure.walk",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Moderate activity", comment: "Metric title — server type MODERATE_ACTIVITY_MINUTES"),
            unitLabel: LocalizedStringResource("min", comment: "Unit — minutes"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .vigorousActivityMinutes,
            sfSymbol: "figure.run",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Vigorous activity", comment: "Metric title — server type VIGOROUS_ACTIVITY_MINUTES"),
            unitLabel: LocalizedStringResource("min", comment: "Unit — minutes"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        // The person's own rating of a night (`SLEEP_QUALITY_SELF`, `score`
        // 1 to 5), written from the night card or the ask on Home. Listed and
        // deleted like any reading; part of no score, so no trend colour.
        .init(
            kind: .sleepQualitySelf,
            sfSymbol: "moon",
            tint: HLSurface.secondary,
            title: LocalizedStringResource(
                "measurements.typeSleepQualitySelf",
                comment: "Metric title — server type SLEEP_QUALITY_SELF, the person's own rating of a night"
            ),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        )
    ]
}
