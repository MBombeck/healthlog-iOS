import Foundation
import Testing
#if SWIFT_PACKAGE
    @testable import HealthLogCore
#else
    @testable import HealthLog
#endif

/// **M11 (Bughunt 3) — every server measurement type has a name and a unit.**
///
/// The Prisma `MeasurementType` enum has 112 members in 1.49 and 1.50 alike;
/// twenty of them (insulin, spirometry, running form, cycling and rowing,
/// effort scores, two notifications, the menopause states) landed on the
/// unknown kind without a name, although the app uploads several of them from
/// Apple Health itself. Units from `unit-map.ts` through the web's
/// `unit-label.ts` (`kcal/(hr·kg)` reads `kcal/kg/h`).
@Suite("M11 — the twenty unnamed server measurement types")
struct ServerHealthMeasurementTypesM11Tests {
    /// `enum MeasurementType` in `prisma/schema.prisma`, verbatim.
    static let prisma: [String] = [
        "WEIGHT", "BLOOD_PRESSURE_SYS", "BLOOD_PRESSURE_DIA", "PULSE", "BODY_FAT",
        "SLEEP_DURATION", "ACTIVITY_STEPS", "BLOOD_GLUCOSE", "TOTAL_BODY_WATER", "BONE_MASS",
        "OXYGEN_SATURATION", "HEART_RATE_VARIABILITY", "RESTING_HEART_RATE", "ACTIVE_ENERGY_BURNED", "FLIGHTS_CLIMBED",
        "WALKING_RUNNING_DISTANCE", "VO2_MAX", "BODY_TEMPERATURE", "FAT_FREE_MASS", "FAT_MASS",
        "MUSCLE_MASS", "SKIN_TEMPERATURE", "PULSE_WAVE_VELOCITY", "VASCULAR_AGE", "VISCERAL_FAT",
        "AUDIO_EXPOSURE_ENV", "AUDIO_EXPOSURE_HEADPHONE", "TIME_IN_DAYLIGHT", "WALKING_STEADINESS", "AUDIO_EXPOSURE_EVENT",
        "RESPIRATORY_RATE", "BODY_MASS_INDEX", "LEAN_BODY_MASS", "WALKING_HEART_RATE_AVERAGE", "WALKING_ASYMMETRY",
        "WALKING_DOUBLE_SUPPORT", "WALKING_STEP_LENGTH", "WALKING_SPEED", "CARDIO_RECOVERY", "WRIST_TEMPERATURE",
        "FALL_COUNT", "SIX_MINUTE_WALK_DISTANCE", "STAIR_ASCENT_SPEED", "STAIR_DESCENT_SPEED", "BREATHING_DISTURBANCES",
        "IRREGULAR_RHYTHM_NOTIFICATION", "HIGH_HEART_RATE_EVENT", "LOW_HEART_RATE_EVENT", "WALKING_STEADINESS_EVENT",
        "BREATHING_DISTURBANCE_EVENT",
        "HYPERTENSION_EVENT", "RECOVERY_SCORE", "STRESS_SCORE", "STRAIN_SCORE", "HRV_RMSSD",
        "DAY_STRAIN", "WORKOUT_STRAIN", "SLEEP_PERFORMANCE", "SLEEP_EFFICIENCY", "SLEEP_CONSISTENCY",
        "SLEEP_NEED", "SLEEP_DEBT", "ENERGY_EXPENDITURE_KJ", "AVERAGE_HEART_RATE", "MAX_HEART_RATE", "SLEEP_DISTURBANCE_COUNT",
        "ANS_CHARGE", "CARDIO_LOAD", "SLEEP_SCORE", "BODY_TEMPERATURE_DEVIATION", "RESILIENCE",
        "PHQ9_SCORE", "GAD7_SCORE", "GRIP_STRENGTH", "PAIN_NRS", "WAIST_CIRCUMFERENCE",
        "WAIST_TO_HEIGHT", "WHO5_SCORE", "SCI_SCORE", "EXERCISE_MINUTES", "STAND_MINUTES",
        "STAND_HOURS", "MINDFUL_MINUTES", "STATE_OF_MIND_VALENCE", "INDOOR_CO2", "INDOOR_TEMPERATURE",
        "INDOOR_HUMIDITY", "AFIB_BURDEN", "BODY_BATTERY", "STRESS_LEVEL", "TRAINING_READINESS",
        "ACUTE_TRAINING_LOAD", "BASAL_ENERGY_BURNED", "BLOOD_KETONES", "LOW_CARDIO_FITNESS_EVENT", "MENOPAUSAL_STATE",
        "BLEEDING_AFTER_MENOPAUSE", "INSULIN_DELIVERY", "INHALER_USAGE", "FEV1", "FVC",
        "PEAK_EXPIRATORY_FLOW", "WORKOUT_EFFORT_SCORE", "ESTIMATED_WORKOUT_EFFORT_SCORE", "PHYSICAL_EFFORT", "CYCLING_DISTANCE",
        "ROWING_DISTANCE", "ROWING_SPEED", "RUNNING_SPEED", "RUNNING_POWER", "RUNNING_GROUND_CONTACT_TIME",
        "RUNNING_VERTICAL_OSCILLATION", "RUNNING_STRIDE_LENGTH",
        // Server 1.51 (#225), the five the app names.
        "EXTRACELLULAR_WATER", "INTRACELLULAR_WATER", "NERVE_RESPONSE_SCORE",
        "MODERATE_ACTIVITY_MINUTES", "VIGOROUS_ACTIVITY_MINUTES",
        // Server 1.51 (#236), the own night rating.
        "SLEEP_QUALITY_SELF"
    ]

    static let page = """
    {
      "measurements": [
        { "id": "r0", "type": "INSULIN_DELIVERY", "value": 1, "unit": "IU", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r1", "type": "PEAK_EXPIRATORY_FLOW", "value": 1, "unit": "L/min", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r2", "type": "FEV1", "value": 1, "unit": "L", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r3", "type": "FVC", "value": 1, "unit": "L", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r4", "type": "INHALER_USAGE", "value": 1, "unit": "count", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r5", "type": "RUNNING_POWER", "value": 1, "unit": "W", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r6", "type": "RUNNING_SPEED", "value": 1, "unit": "m/s", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r7", "type": "RUNNING_STRIDE_LENGTH", "value": 1, "unit": "m", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r8", "type": "RUNNING_VERTICAL_OSCILLATION", "value": 1, "unit": "cm", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r9", "type": "RUNNING_GROUND_CONTACT_TIME", "value": 1, "unit": "ms", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r10", "type": "CYCLING_DISTANCE", "value": 1, "unit": "m", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r11", "type": "ROWING_DISTANCE", "value": 1, "unit": "m", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r12", "type": "ROWING_SPEED", "value": 1, "unit": "m/s", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r13", "type": "PHYSICAL_EFFORT", "value": 1, "unit": "kcal/(hr·kg)", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r14", "type": "WORKOUT_EFFORT_SCORE", "value": 1, "unit": "score", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r15", "type": "ESTIMATED_WORKOUT_EFFORT_SCORE", "value": 1, "unit": "score", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r16", "type": "HYPERTENSION_EVENT", "value": 1, "unit": "event", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r17", "type": "LOW_CARDIO_FITNESS_EVENT", "value": 1, "unit": "event", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r18", "type": "BLEEDING_AFTER_MENOPAUSE", "value": 1, "unit": "flow", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" },
        { "id": "r19", "type": "MENOPAUSAL_STATE", "value": 1, "unit": "state", "measuredAt": "2026-11-10T08:00:00Z", "source": "APPLE_HEALTH" }
      ],
      "meta": { "total": 20, "limit": 400, "offset": 0 }
    }
    """

    static let expected: [String: MetricKind] = [
        "r0": .insulinDelivery,
        "r1": .peakExpiratoryFlow,
        "r2": .fev1,
        "r3": .fvc,
        "r4": .inhalerUsage,
        "r5": .runningPower,
        "r6": .runningSpeed,
        "r7": .runningStrideLength,
        "r8": .runningVerticalOscillation,
        "r9": .runningGroundContactTime,
        "r10": .cyclingDistance,
        "r11": .rowingDistance,
        "r12": .rowingSpeed,
        "r13": .physicalEffort,
        "r14": .workoutEffortScore,
        "r15": .estimatedWorkoutEffortScore,
        "r16": .hypertensionEvent,
        "r17": .lowCardioFitnessEvent,
        "r18": .bleedingAfterMenopause,
        "r19": .menopausalState
    ]

    @Test("every Prisma type decodes onto a named kind")
    func everyServerTypeIsNamed() {
        // Server 1.50 (#210) added SLEEP_DEBT, 1.51 (#225) the Body
        // Scan water split, the nerve score and the intensity minutes.
        #expect(Self.prisma.count == 119)
        for raw in Self.prisma {
            let type = ServerMeasurementType(rawValue: raw)
            #expect(type != nil && type != .unknown, "\(raw) is unknown to the app")
            #expect(type?.metricKind?.isUnknown == false, "\(raw) has no kind")
        }
    }

    @Test("a page with all twenty decodes onto twenty named kinds with a title")
    func pageDecodes() throws {
        let page = try JSONDecoder.hlDefault.decode(MeasurementListWireResponse.self, from: Data(Self.page.utf8))
        #expect(page.measurements.count == 20)
        for row in page.measurements {
            let domain = try #require(row.toDomain(), "row \(row.id)")
            #expect(domain.kind == Self.expected[row.id], "row \(row.id)")
            #expect(!domain.kind.displayName.isEmpty)
            #expect(domain.kind.displayName != MetricKind.unknown.displayName)
        }
        #expect(Set(Self.expected.values.map(\.displayName)).count == 20)
    }

    @Test("units as the web shows them")
    func units() {
        #expect(MetricKind.fev1.unit == "L")
        #expect(MetricKind.fvc.unit == "L")
        #expect(MetricKind.peakExpiratoryFlow.unit == "L/min")
        #expect(MetricKind.runningPower.unit == "W")
        #expect(MetricKind.runningSpeed.unit == "m/s")
        #expect(MetricKind.runningVerticalOscillation.unit == "cm")
        #expect(MetricKind.runningGroundContactTime.unit == "ms")
        #expect(MetricKind.cyclingDistance.unit == "m")
        #expect(MetricKind.physicalEffort.unit == "kcal/kg/h")
        #expect(!MetricKind.insulinDelivery.unit.isEmpty)
        #expect(!MetricKind.inhalerUsage.unit.isEmpty)
        // Score, event, state and flow show no unit, like the web.
        #expect(MetricKind.workoutEffortScore.unit.isEmpty)
        #expect(MetricKind.hypertensionEvent.unit.isEmpty)
        #expect(MetricKind.menopausalState.unit.isEmpty)
        #expect(MetricKind.bleedingAfterMenopause.unit.isEmpty)
    }

    @Test("kind-scoped reads name the server type, distances sum per day")
    func routing() {
        for (raw, kind) in [("FEV1", MetricKind.fev1), ("CYCLING_DISTANCE", .cyclingDistance), ("MENOPAUSAL_STATE", .menopausalState)] {
            #expect(kind.availabilitySummaryKey == raw)
        }
        #expect(MetricKind.cyclingDistance.isCumulative)
        #expect(MetricKind.rowingDistance.isCumulative)
        #expect(!MetricKind.runningSpeed.isCumulative)
    }
}
