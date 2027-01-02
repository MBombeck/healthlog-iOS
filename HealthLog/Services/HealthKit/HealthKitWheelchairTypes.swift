import Foundation

/// Wheelchair pushes and wheelchair distance (server 1.51.0, #219).
///
/// | HealthKit | server type | wire unit | value |
/// |---|---|---|---|
/// | `PushCount` | `WHEELCHAIR_PUSHES` | `count` | the day's sum, a whole number |
/// | `DistanceWheelchair` | `WHEELCHAIR_DISTANCE` | `m` | the day's sum in metres |
///
/// Both are day totals like steps: `stats:<identifier>:<YYYY-MM-DD>` from a
/// cumulative-sum statistics query in the account's zone, overwritten on every
/// re-post. Until the configured server is known to map them (1.51.0, or its
/// `acceptedTypes`) they are neither collected nor sent
/// (``HealthKitServerTypeGate``), and an installation that went through the
/// HealthKit sheet before is asked for them after the "new data types" card.
///
/// `DistanceWheelchair` stays a workout distance type in
/// `WorkoutHealthKitMapping` as well; this is the day total beside it.
enum HealthKitWheelchairTypes {
    static let pushCount = "HKQuantityTypeIdentifierPushCount"
    static let distanceWheelchair = "HKQuantityTypeIdentifierDistanceWheelchair"

    /// Both, in card and sweep order.
    static let identifiers: [String] = [pushCount, distanceWheelchair]

    /// The first server release whose batch route maps them.
    static let minimumServerVersion = "1.51.0"

    /// The server's unit for each (`unit-map.ts`).
    static let wireUnitByIdentifier: [String: String] = [
        pushCount: "count",
        distanceWheelchair: "m"
    ]

    /// The server's plausibility band per day (`value-ranges.ts`), in the wire
    /// unit. A day outside it would be answered out of range, so it is not sent.
    static let plausibleRange: [String: ClosedRange<Double>] = [
        pushCount: 0 ... 100_000,
        distanceWheelchair: 0 ... 300_000
    ]

    /// The row as it goes on the wire, or `nil` when it must not be sent.
    /// Pushes are a count, so the sum is rounded to a whole number; a day
    /// outside the server's band is dropped. Every other type passes unchanged.
    static func wireRow(_ row: HealthKitDailyStatRow) -> HealthKitDailyStatRow? {
        guard let range = plausibleRange[row.hkIdentifier] else { return row }
        let value = row.hkIdentifier == pushCount ? row.value.rounded() : row.value
        guard value.isFinite, range.contains(value) else { return nil }
        guard value != row.value else { return row }
        return HealthKitDailyStatRow(
            hkIdentifier: row.hkIdentifier,
            dayStart: row.dayStart,
            dayKey: row.dayKey,
            value: value,
            unit: row.unit,
            timeZoneIdentifier: row.timeZoneIdentifier
        )
    }
}
