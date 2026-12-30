import Foundation
import SwiftUI

/// The short form of a metric's name for one-line slots (#204, server
/// glossary short forms, HealthLog#1553).
///
/// The server team and the app share one short form per metric and language:
/// `terms.<locale>.short` of the concept `metric.<camelType>` in the web
/// glossary (copy: `scripts/l10n/web-glossary.json`), carried by the key
/// `measurements.shortType<Type>`, the web's own key. A language without a
/// short form carries the full name under that key, as on the web.
///
/// The short form stands only where one line is all there is: a dashboard or
/// Insights tile, a pill of the Insights tab strip, the head of a metric's
/// page and a one-line measurement row. Running text, the measurement table,
/// filters, the doctor report and VoiceOver keep ``MetricKindDescriptor/title``
/// (``shortTitleText`` carries the full name as its accessibility label).
/// A metric without an entry here has no short form, so ``shortTitle`` is its
/// title; a rejected proposal never gets one.
public extension MetricKindDescriptor {
    /// The shared short form, or ``title`` where the metric has none or keeps
    /// its full name (``keepsFullName``).
    var shortTitle: LocalizedStringResource {
        if Self.keepsFullName.contains(kind) { return title }
        return Self.shortTitles[kind] ?? title
    }

    /// The exception: these metrics stand under their full name everywhere,
    /// although the glossary has a short form. The names were written out
    /// before it came and fit their lines, and "BP" over the blood pressure
    /// page says less than its name.
    internal static let keepsFullName: Set<MetricKind> = [.bloodPressure, .strainScore, .stressScore]

    /// The short form as a text that VoiceOver reads as the full name.
    var shortTitleText: Text {
        Text(shortTitle).accessibilityLabel(Text(title))
    }

    /// Kinds with a shared short form, one literal each so the keys are
    /// extracted into the catalog.
    internal static let shortTitles: [MetricKind: LocalizedStringResource] = [
        .acuteTrainingLoad: LocalizedStringResource(
            "measurements.shortTypeAcuteTrainingLoad",
            comment: "Short metric name, Acute training load"
        ),
        .audioExposureEnvironment: LocalizedStringResource(
            "measurements.shortTypeAudioExposureEnv",
            comment: "Short metric name, Environmental sound level"
        ),
        .audioExposureEvent: LocalizedStringResource(
            "measurements.shortTypeAudioExposureEvent",
            comment: "Short metric name, Loud audio notification"
        ),
        .audioExposureHeadphone: LocalizedStringResource(
            "measurements.shortTypeAudioExposureHeadphone",
            comment: "Short metric name, Headphone level"
        ),
        .averageHeartRate: LocalizedStringResource(
            "measurements.shortTypeAverageHeartRate",
            comment: "Short metric name, Average heart rate"
        ),
        .bloodPressure: LocalizedStringResource("measurements.shortTypeBloodPressure", comment: "Short metric name, Blood pressure"),
        .bodyTemperatureDeviation: LocalizedStringResource(
            "measurements.shortTypeBodyTemperatureDeviation",
            comment: "Short metric name, Body temperature deviation"
        ),
        .bodyWater: LocalizedStringResource("measurements.shortTypeTotalBodyWater", comment: "Short metric name, Total body water"),
        .breathingDisturbanceEvent: LocalizedStringResource(
            "measurements.shortTypeBreathingDisturbanceEvent",
            comment: "Short metric name, Breathing disturbance event"
        ),
        .cardioRecovery: LocalizedStringResource("measurements.shortTypeCardioRecovery", comment: "Short metric name, Cardio recovery"),
        .cyclingDistance: LocalizedStringResource("measurements.shortTypeCyclingDistance", comment: "Short metric name, Cycling distance"),
        .distanceWalkingRunning: LocalizedStringResource(
            "measurements.shortTypeWalkingRunningDistance",
            comment: "Short metric name, Walking + running distance"
        ),
        .estimatedWorkoutEffortScore: LocalizedStringResource(
            "measurements.shortTypeEstimatedWorkoutEffortScore",
            comment: "Short metric name, Estimated workout effort"
        ),
        .highHeartRateEvent: LocalizedStringResource(
            "measurements.shortTypeHighHeartRateEvent",
            comment: "Short metric name, High heart rate event"
        ),
        .hypertensionEvent: LocalizedStringResource(
            "measurements.shortTypeHypertensionEvent",
            comment: "Short metric name, Hypertension notification"
        ),
        .indoorHumidity: LocalizedStringResource("measurements.shortTypeIndoorHumidity", comment: "Short metric name, Indoor humidity"),
        .insulinDelivery: LocalizedStringResource("measurements.shortTypeInsulinDelivery", comment: "Short metric name, Insulin delivery"),
        .irregularRhythmNotification: LocalizedStringResource(
            "measurements.shortTypeIrregularRhythmNotification",
            comment: "Short metric name, Irregular rhythm notification"
        ),
        .leanBodyMass: LocalizedStringResource("measurements.shortTypeLeanBodyMass", comment: "Short metric name, Lean body mass"),
        .lowCardioFitnessEvent: LocalizedStringResource(
            "measurements.shortTypeLowCardioFitnessEvent",
            comment: "Short metric name, Low cardio fitness notification"
        ),
        .lowHeartRateEvent: LocalizedStringResource(
            "measurements.shortTypeLowHeartRateEvent",
            comment: "Short metric name, Low heart rate event"
        ),
        .maxHeartRate: LocalizedStringResource("measurements.shortTypeMaxHeartRate", comment: "Short metric name, Max heart rate"),
        .mindfulMinutes: LocalizedStringResource("measurements.shortTypeMindfulMinutes", comment: "Short metric name, Mindful minutes"),
        .peakExpiratoryFlow: LocalizedStringResource(
            "measurements.shortTypePeakExpiratoryFlow",
            comment: "Short metric name, Peak expiratory flow"
        ),
        .physicalEffort: LocalizedStringResource("measurements.shortTypePhysicalEffort", comment: "Short metric name, Physical effort"),
        .respiratoryRate: LocalizedStringResource("measurements.shortTypeRespiratoryRate", comment: "Short metric name, Respiratory rate"),
        .runningGroundContactTime: LocalizedStringResource(
            "measurements.shortTypeRunningGroundContactTime",
            comment: "Short metric name, Ground contact time"
        ),
        .runningStrideLength: LocalizedStringResource(
            "measurements.shortTypeRunningStrideLength",
            comment: "Short metric name, Running stride length"
        ),
        .runningVerticalOscillation: LocalizedStringResource(
            "measurements.shortTypeRunningVerticalOscillation",
            comment: "Short metric name, Vertical oscillation"
        ),
        .sixMinuteWalk: LocalizedStringResource(
            "measurements.shortTypeSixMinuteWalkDistance",
            comment: "Short metric name, Six-minute walk"
        ),
        .skinTemperature: LocalizedStringResource("measurements.shortTypeSkinTemperature", comment: "Short metric name, Skin temperature"),
        .sleepNeed: LocalizedStringResource("measurements.shortTypeSleepNeed", comment: "Short metric name, Sleep need"),
        .stairAscentSpeed: LocalizedStringResource(
            "measurements.shortTypeStairAscentSpeed",
            comment: "Short metric name, Stair ascent speed"
        ),
        .strainScore: LocalizedStringResource("measurements.shortTypeStrainScore", comment: "Short metric name, Strain score"),
        .stressScore: LocalizedStringResource("measurements.shortTypeStressScore", comment: "Short metric name, Stress score"),
        .timeInDaylight: LocalizedStringResource("measurements.shortTypeTimeInDaylight", comment: "Short metric name, Time in daylight"),
        .waistCircumference: LocalizedStringResource(
            "measurements.shortTypeWaistCircumference",
            comment: "Short metric name, Waist circumference"
        ),
        .waistToHeight: LocalizedStringResource("measurements.shortTypeWaistToHeight", comment: "Short metric name, Waist-to-height ratio"),
        .walkingDoubleSupport: LocalizedStringResource(
            "measurements.shortTypeWalkingDoubleSupport",
            comment: "Short metric name, Walking double support"
        ),
        .walkingHeartRate: LocalizedStringResource(
            "measurements.shortTypeWalkingHeartRateAverage",
            comment: "Short metric name, Walking heart rate"
        ),
        .walkingSpeed: LocalizedStringResource("measurements.shortTypeWalkingSpeed", comment: "Short metric name, Walking speed"),
        .walkingSteadinessEvent: LocalizedStringResource(
            "measurements.shortTypeWalkingSteadinessEvent",
            comment: "Short metric name, Walking steadiness notification"
        ),
        .who5Score: LocalizedStringResource("measurements.shortTypeWho5Score", comment: "Short metric name, WHO-5 well-being"),
        .workoutEffortScore: LocalizedStringResource(
            "measurements.shortTypeWorkoutEffortScore",
            comment: "Short metric name, Workout effort"
        ),
        .wristTemperature: LocalizedStringResource(
            "measurements.shortTypeWristTemperature",
            comment: "Short metric name, Wrist temperature"
        ),
        .hrv: LocalizedStringResource("measurements.shortTypeHeartRateVariability", comment: "Short metric name, HRV"),
        .bmi: LocalizedStringResource("measurements.shortTypeBodyMassIndex", comment: "Short metric name, BMI"),
        .hrvRMSSD: LocalizedStringResource("measurements.shortTypeHrvRmssd", comment: "Short metric name, HRV (RMSSD)"),
        .sciScore: LocalizedStringResource("measurements.shortTypeSciScore", comment: "Short metric name, Sleep Condition Indicator"),
        .afibBurden: LocalizedStringResource("measurements.shortTypeAfibBurden", comment: "Short metric name, AFib burden")
    ]
}

public extension MetricKind {
    /// The localized short form for a one-line slot (``MetricKindDescriptor/shortTitle``).
    var shortDisplayName: String {
        String(localized: descriptor.shortTitle)
    }
}
