import Foundation

/// The distance types a workout alone needs (#377): since iOS 18 Apple
/// Health keeps rowing, paddling, cross-country skiing and skating apart from
/// walking and running, like downhill snow sports before. The app reads them
/// only through the workout's own sum (`WorkoutHealthKitMapping`), so no server
/// has to know the types; an installation from before is asked for them with
/// the "new types" row on Home.
///
/// Rowing is a day total as well (``AppleHealthIngestQuantityTypes``).
enum HealthKitWorkoutDistanceTypes {
    static let identifiers: [String] = [
        "HKQuantityTypeIdentifierDistanceRowing",
        "HKQuantityTypeIdentifierDistancePaddleSports",
        "HKQuantityTypeIdentifierDistanceCrossCountrySkiing",
        "HKQuantityTypeIdentifierDistanceSkatingSports",
        "HKQuantityTypeIdentifierDistanceDownhillSnowSports"
    ]
}
