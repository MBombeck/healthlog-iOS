import Foundation
import SwiftUI

// Bughunt 3 M11: descriptors for twenty server types the app uploads from
// Apple Health or shows from the server, which used to arrive as an unknown
// metric without name or unit. Titles are the web's `measurements.type*`,
// units the server's `unit-map.ts` read through the web's `unit-label.ts`
// (IU and puffs are words; score, event, state and flow show none).
// `kcal/(hr·kg)` reads `kcal/kg/h` here, the same unit without the dot.

extension MetricKindDescriptor {
    static let serverHealthTypeDescriptors: [MetricKindDescriptor] = [
        .init(
            kind: .insulinDelivery,
            sfSymbol: "syringe",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Insulin delivery", comment: "Metric title — server type INSULIN_DELIVERY"),
            unitLabel: LocalizedStringResource("measurements.unit.insulinUnits", comment: "Unit for Insulin delivery"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .peakExpiratoryFlow,
            sfSymbol: "lungs",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Peak expiratory flow", comment: "Metric title — server type PEAK_EXPIRATORY_FLOW"),
            unitLabel: LocalizedStringResource("L/min", comment: "Unit for Peak expiratory flow"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .fev1,
            sfSymbol: "lungs",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("FEV1", comment: "Metric title — server type FEV1"),
            unitLabel: LocalizedStringResource("L", comment: "Unit for FEV1"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal2,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .fvc,
            sfSymbol: "lungs",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Forced vital capacity", comment: "Metric title — server type FVC"),
            unitLabel: LocalizedStringResource("L", comment: "Unit for Forced vital capacity"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal2,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .inhalerUsage,
            sfSymbol: "lungs",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Inhaler usage", comment: "Metric title — server type INHALER_USAGE"),
            unitLabel: LocalizedStringResource("measurements.unit.puffs", comment: "Unit for Inhaler usage"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .runningPower,
            sfSymbol: "bolt",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Running power", comment: "Metric title — server type RUNNING_POWER"),
            unitLabel: LocalizedStringResource("W", comment: "Unit for Running power"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .runningSpeed,
            sfSymbol: "figure.run",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Running speed", comment: "Metric title — server type RUNNING_SPEED"),
            unitLabel: LocalizedStringResource("m/s", comment: "Unit for Running speed"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal2,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .runningStrideLength,
            sfSymbol: "figure.run",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Running stride length", comment: "Metric title — server type RUNNING_STRIDE_LENGTH"),
            unitLabel: LocalizedStringResource("m", comment: "Unit for Running stride length"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal2,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .runningVerticalOscillation,
            sfSymbol: "arrow.up.and.down",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Vertical oscillation", comment: "Metric title — server type RUNNING_VERTICAL_OSCILLATION"),
            unitLabel: LocalizedStringResource("cm", comment: "Unit for Vertical oscillation"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .runningGroundContactTime,
            sfSymbol: "shoeprints.fill",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Ground contact time", comment: "Metric title — server type RUNNING_GROUND_CONTACT_TIME"),
            unitLabel: LocalizedStringResource("ms", comment: "Unit for Ground contact time"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .cyclingDistance,
            sfSymbol: "bicycle",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Cycling distance", comment: "Metric title — server type CYCLING_DISTANCE"),
            unitLabel: LocalizedStringResource("m", comment: "Unit for Cycling distance"),
            trendPolarity: .higherIsBetter,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .groupedInteger,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .rowingDistance,
            sfSymbol: "figure.rower",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Rowing distance", comment: "Metric title — server type ROWING_DISTANCE"),
            unitLabel: LocalizedStringResource("m", comment: "Unit for Rowing distance"),
            trendPolarity: .higherIsBetter,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .groupedInteger,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .wheelchairPushes,
            sfSymbol: "figure.roll",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Wheelchair pushes", comment: "Metric title — server type WHEELCHAIR_PUSHES"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .groupedInteger,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .wheelchairDistance,
            sfSymbol: "figure.roll",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Wheelchair distance", comment: "Metric title — server type WHEELCHAIR_DISTANCE"),
            unitLabel: LocalizedStringResource("m", comment: "Unit for Wheelchair distance"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .groupedInteger,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .rowingSpeed,
            sfSymbol: "figure.rower",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Rowing speed", comment: "Metric title — server type ROWING_SPEED"),
            unitLabel: LocalizedStringResource("m/s", comment: "Unit for Rowing speed"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal2,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .physicalEffort,
            sfSymbol: "flame",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Physical effort", comment: "Metric title — server type PHYSICAL_EFFORT"),
            unitLabel: LocalizedStringResource("kcal/kg/h", comment: "Unit for Physical effort"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .workoutEffortScore,
            sfSymbol: "gauge.with.dots.needle.50percent",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Workout effort", comment: "Metric title — server type WORKOUT_EFFORT_SCORE"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .estimatedWorkoutEffortScore,
            sfSymbol: "gauge.with.dots.needle.50percent",
            tint: HLSurface.secondary,
            title: LocalizedStringResource(
                "Estimated workout effort",
                comment: "Metric title — server type ESTIMATED_WORKOUT_EFFORT_SCORE"
            ),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .decimal1,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .hypertensionEvent,
            sfSymbol: "heart.text.square",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Hypertension notification", comment: "Metric title — server type HYPERTENSION_EVENT"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .lowerIsBetter,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No events recorded", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .lowCardioFitnessEvent,
            sfSymbol: "heart.text.square",
            tint: HLSurface.secondary,
            title: LocalizedStringResource(
                "Low cardio fitness notification",
                comment: "Metric title — server type LOW_CARDIO_FITNESS_EVENT"
            ),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .lowerIsBetter,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No events recorded", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .bleedingAfterMenopause,
            sfSymbol: "drop",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Bleeding after menopause", comment: "Metric title — server type BLEEDING_AFTER_MENOPAUSE"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No events recorded", comment: "Empty state — no readings of this type")
        ),
        .init(
            kind: .menopausalState,
            sfSymbol: "circle.dashed",
            tint: HLSurface.secondary,
            title: LocalizedStringResource("Menopausal state", comment: "Metric title — server type MENOPAUSAL_STATE"),
            unitLabel: LocalizedStringResource("", comment: "Unit — none shown"),
            trendPolarity: .neutral,
            renderHint: .scalar,
            supportsDrillDown: true,
            formatStyle: .integer,
            emptyStateCopy: LocalizedStringResource("No data yet", comment: "Empty state — no readings of this type")
        )
    ]
}
