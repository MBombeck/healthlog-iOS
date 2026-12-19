import Foundation

/// **The one rule for which heart-rate-variability measure a surface shows**,
/// the server's rule (`src/lib/measurements/hrv-measure.ts`, HealthLog#2013).
///
/// HRV is stored as two different statistics: RMSSD (`HRV_RMSSD`, the nightly
/// beat-to-beat measure Garmin, Oura, Polar, WHOOP and an iOS 27 Apple Watch
/// report) and SDNN (`HEART_RATE_VARIABILITY`, Apple Health). They share a
/// unit and nothing else, so no figure ever combines them.
///
/// When the account has any RMSSD reading, RMSSD is its HRV: the HRV page with
/// its summary, usual range and assessment, its sources, the Today tile and
/// the vitals row all take it. SDNN is used only when there is no RMSSD at
/// all, and keeps its own chart beside it otherwise. "Any" is all time, as on
/// the server: the summaries slice's `count`, not its 30-day mean.
///
/// From 1.51.0 the server sends its decision (`hrvMeasure`, #233); the
/// app reads it where it arrives and prefers it. Until then, and whenever it
/// is missing, the app applies the same rule to the same counts. Every surface
/// that has to choose asks ``primary(hasReadings:blocked:)`` or the family.
enum HRVMeasureRule {
    /// The two measures, in the order a surface prefers them.
    static let order: [MetricKind] = [.hrvRMSSD, .hrv]

    /// The account's HRV measure: the first in ``order`` with readings, `nil`
    /// with neither.
    ///
    /// `blocked` holds the measures a switched-off module hides (RMSSD belongs
    /// to the recovery module). A blocked measure stands in only when no other
    /// one has readings, exactly as the server's `readPrimaryHrvMeasure` does.
    static func primary(
        hasReadings: (MetricKind) -> Bool,
        blocked: Set<MetricKind> = []
    ) -> MetricKind? {
        order.first { hasReadings($0) && !blocked.contains($0) }
            ?? order.first(where: hasReadings)
    }

    /// The rule over the summaries slice: a measure has readings when its
    /// summary counts at least one.
    static func primary(
        in summaries: [String: MeasurementAvailabilityDTO.CountSummary],
        blocked: Set<MetricKind> = []
    ) -> MetricKind? {
        primary(hasReadings: { measures(in: summaries).contains($0) }, blocked: blocked)
    }

    /// The kind for a server `MeasurementType` name of an HRV measure, `nil`
    /// for any other name.
    static func kind(forWire wire: String) -> MetricKind? {
        order.first { $0.availabilitySummaryKey == wire }
    }

    /// The HRV measures the summaries count at least one reading for, in
    /// ``order``.
    static func measures(in summaries: [String: MeasurementAvailabilityDTO.CountSummary]) -> [MetricKind] {
        order.filter { kind in
            guard let key = kind.availabilitySummaryKey else { return false }
            return (summaries[key]?.count ?? 0) > 0
        }
    }
}
