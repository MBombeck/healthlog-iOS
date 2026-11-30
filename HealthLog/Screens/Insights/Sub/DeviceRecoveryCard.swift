import SwiftUI

/// **A device's own recovery, under the device's name** (server 1.50, web
/// `device-recovery-block.tsx` / `device-score-rows.ts`).
///
/// `RECOVERY_SCORE` is written by WHOOP, Oura and Polar and by HealthLog's
/// nightly readiness job (`COMPUTED`), so the type alone does not say whose
/// number it is. The label comes from the row's source ("WHOOP Recovery",
/// "Oura Readiness", "Polar Nightly Recharge"), the latest value stands on
/// the device's own scale (WHOOP in percent, Polar's 1 to 6 status), and
/// the course covers the last two weeks of that one source. Neutral on
/// purpose: a vendor's number gets no HealthLog band.
///
/// Built from the rows the metric page already loaded, so it needs no field
/// and no route a 1.49 server lacks.
enum DeviceRecoveryPresentation {
    /// The course the card draws, in days.
    nonisolated static let courseDays = 14
    /// Polar's Nightly Recharge is a 1 to 6 status, stored rescaled to 0 to 100.
    nonisolated static let polarScaleMax = 6

    /// The device sources that write a recovery of their own, with the web's name.
    nonisolated static func label(for source: MeasurementSource) -> String? {
        switch source {
        case .whoop: String(localized: "measurements.typeRecoveryScoreWhoop")
        case .oura: String(localized: "measurements.typeRecoveryScoreOura")
        case .polar: String(localized: "measurements.typeRecoveryScorePolar")
        default: nil
        }
    }

    /// The vendor's own sleep score, named as the vendor names it (web
    /// `DEVICE_SLEEP_SCORE_LABEL_KEYS`): Oura, Garmin and Withings write
    /// `SLEEP_SCORE`; any other source has no vendor name.
    nonisolated static func sleepScoreLabel(for source: MeasurementSource) -> String? {
        switch source {
        case .oura: String(localized: "measurements.typeSleepScoreOura")
        case .garmin: String(localized: "measurements.typeSleepScoreGarmin")
        case .withings: String(localized: "measurements.typeSleepScoreWithings")
        default: nil
        }
    }

    /// The title of a device score's metric page: the vendor's name for the
    /// newest reading's source ("Garmin Schlafscore"), so the device's
    /// number never stands under HealthLog's own score name. Any other
    /// metric, or a reading without a vendor, keeps its name.
    ///
    /// Recovery keeps its own name ("Erholung", Alex, 29 Nov 2026): under
    /// Gerätewerte the page has one title, and "WHOOP Recovery" over it
    /// only repeated that name in English. Whose number it is stands on the
    /// device card (``brand(for:)``).
    nonisolated static func pageTitle(kind: MetricKind, latestSource: MeasurementSource?) -> String? {
        guard let latestSource else { return nil }
        return switch kind {
        case .sleepScore: sleepScoreLabel(for: latestSource)
        default: nil
        }
    }

    /// The device a recovery comes from, as the card names it ("WHOOP",
    /// "Oura", "Polar"); `nil` for a source that writes no recovery of its own.
    nonisolated static func brand(for source: MeasurementSource) -> String? {
        switch source {
        case .whoop: String(localized: "WHOOP")
        case .oura: String(localized: "Oura")
        case .polar: String(localized: "Polar")
        default: nil
        }
    }

    /// Polar's stored 0 to 100 back on its 1 to 6 scale (web `polarRechargeStatus`).
    nonisolated static func polarStatus(_ stored: Double) -> Int {
        Int((1 + stored / 100 * Double(polarScaleMax - 1)).rounded())
    }

    /// The latest value on the device's scale: "63 %", "4 von 6", "78".
    nonisolated static func valueText(_ stored: Double, source: MeasurementSource) -> String {
        switch source {
        case .polar:
            String(localized: "insights.deviceScores.valueOfScale \(polarStatus(stored)) \(polarScaleMax)")
        case .whoop:
            HLNumberFormat.percent(Int(stored.rounded()))
        default:
            String(Int(stored.rounded()))
        }
    }

    /// What the card shows: the newest device source, its latest row and
    /// its two-week course, oldest first.
    struct Reading: Equatable {
        let source: MeasurementSource
        let label: String
        let latest: Double
        let latestAt: Date
        let course: [Double]
    }

    /// The device recovery in `rows`, or `nil` when only HealthLog's proxy
    /// wrote one. Never a proxy row, never two sources in one course.
    nonisolated static func reading(rows: [Measurement], now: Date = Date()) -> Reading? {
        let recovery = rows
            .filter { $0.kind == .recoveryScore }
            .sorted { $0.recordedAt > $1.recordedAt }
        guard let newest = recovery.first(where: { label(for: $0.source) != nil }),
              let name = label(for: newest.source) else { return nil }
        let since = now.addingTimeInterval(-Double(courseDays) * 86400)
        let own = recovery.filter { $0.source == newest.source }
        let course = own
            .filter { $0.recordedAt >= since }
            .map(\.value.primaryComponent)
            .reversed()
        return Reading(
            source: newest.source,
            label: name,
            latest: newest.value.primaryComponent,
            latestAt: newest.recordedAt,
            course: Array(course)
        )
    }
}

/// The card on the recovery metric page under Gerätewerte.
struct DeviceRecoveryCard: View {
    let reading: DeviceRecoveryPresentation.Reading

    var body: some View {
        HLCard {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                // The device, not its English product name: the page's title
                // already names the value.
                Text(verbatim: DeviceRecoveryPresentation.brand(for: reading.source) ?? reading.label)
                    .hlText(.cardTitle)
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.sm) {
                    Text(verbatim: DeviceRecoveryPresentation.valueText(reading.latest, source: reading.source))
                        .hlText(.tileValue)
                        .monospacedDigit()
                    Text(verbatim: HLDateFormat.shortDayMonth(reading.latestAt))
                        .hlText(.footnote)
                }
                if reading.course.count >= 2 {
                    HLSparkline(values: reading.course)
                        .frame(height: 64)
                        .accessibilityHidden(true)
                    Text(verbatim: String(localized: "insights.scores.historyWindow \(DeviceRecoveryPresentation.courseDays)"))
                        .hlText(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("insights.deviceRecovery.\(reading.source.rawValue)")
    }
}
