import SwiftUI

/// v1.25 — the "drifting from your normal" awareness card.
///
/// Renders `GET /api/insights/health-status` (`InsightsHealthStatusDTO`): vitals
/// sitting outside the user's personal band today (deviations) plus dated,
/// sustained level shifts (changepoints). **Server-authoritative,
/// render-don't-recompute** — the bands + shifts arrive already finished; iOS
/// only resolves a localized metric label from the type token and paints.
///
/// **Non-diagnostic framing** mirrors the server's register ("Awareness only,
/// never a diagnosis"). The card **self-suppresses** when the read is absent /
/// not present, exactly like the other conditional insight cards.
struct InsightsHealthStatusCard: View {
    let status: InsightsHealthStatusDTO?

    var body: some View {
        // A vital this build cannot name has no row.
        let deviations = (status?.deviations ?? []).filter { ServerName.measurement($0.type) != nil }
        let shifts = (status?.shifts ?? []).filter { ServerName.measurement($0.metric) != nil }
        if status?.hasContent == true, !(deviations.isEmpty && shifts.isEmpty) {
            // A card head (15 semibold), not the label over a key figure.
            HLCard("clinicalSignals.healthStatus.title") {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    VStack(alignment: .leading, spacing: HLSpace.sm) {
                        ForEach(deviations) { deviation in
                            DeviationRow(deviation: deviation)
                        }
                        ForEach(shifts) { shift in
                            ShiftRow(shift: shift)
                        }
                    }

                    // 1.0.3 (App Review 1.4.1) — how the personal band and the
                    // level shifts are derived, plus the literature behind them.
                    HLSourcesLink(topic: .healthStatus)
                }
            }
            .accessibilityIdentifier("insights.clinicalSignals.healthStatus")
        }
    }
}

/// One out-of-band vital: metric name + today's value + the calm "outside your
/// usual range" subline (with the personal band).
private struct DeviationRow: View {
    let deviation: InsightsHealthStatusDTO.Deviation

    var body: some View {
        HStack(alignment: .top, spacing: HLSpace.sm) {
            Image(systemName: deviation.isAbove ? "arrow.up" : "arrow.down")
                .hlText(.rowSubtitle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: HLSpace.xs) {
                    Text(name)
                        .hlText(.rowTitle)
                    Spacer(minLength: 0)
                    Text(Self.format(deviation.value))
                        .font(.hlSubhead.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(HLText.primary)
                }
                Text(subline)
                    .hlText(.rowSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        ServerName.measurement(deviation.type) ?? ""
    }

    private var subline: String {
        let band = String(
            format: InsightsHealthStatusCard.bandTemplate(basis: deviation.basis),
            Self.format(deviation.low),
            Self.format(deviation.high)
        )
        let direction = deviation.isAbove
            ? String(localized: "clinicalSignals.healthStatus.deviation.above")
            : String(localized: "clinicalSignals.healthStatus.deviation.below")
        return "\(direction), \(band)"
    }

    static func format(_ value: Double) -> String {
        HLValueFormat.number(value, fractionDigits: 0 ... 1)
    }
}

/// One dated level shift: metric name + the calm "shifted higher/lower since
/// {date}" subline.
private struct ShiftRow: View {
    let shift: InsightsHealthStatusDTO.Shift

    var body: some View {
        HStack(alignment: .top, spacing: HLSpace.sm) {
            Image(systemName: shift.isUp ? "chart.line.uptrend.xyaxis" : "chart.line.downtrend.xyaxis")
                .hlText(.rowSubtitle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: HLSpace.xxs) {
                Text(name)
                    .hlText(.rowTitle)
                Text(subline)
                    .hlText(.rowSubtitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: String {
        ServerName.measurement(shift.metric) ?? ""
    }

    private var subline: String {
        InsightsHealthStatusCard.shiftSubline(shift)
    }
}

extension InsightsHealthStatusCard {
    /// N8 (bughunt 6): the break date as a date ("since 12 Nov"), never the
    /// raw key, and the levels before and after as the web card shows them.
    static func shiftSubline(_ shift: InsightsHealthStatusDTO.Shift) -> String {
        let date = EnvironmentScreen.displayDate(shift.breakDate) ?? shift.breakDate
        let before = HLValueFormat.number(shift.beforeMean, fractionDigits: 0 ... 1)
        let after = HLValueFormat.number(shift.afterMean, fractionDigits: 0 ... 1)
        return shift.isUp
            ? String(localized: "clinicalSignals.healthStatus.shift.up.levels \(date) \(before) \(after)")
            : String(localized: "clinicalSignals.healthStatus.shift.down.levels \(date) \(before) \(after)")
    }
}

extension InsightsHealthStatusCard {
    /// #126 P2 (v1.40.3) — `basis: sameHours` means the band is the usual
    /// range for this time of day (a day still in progress), and the line says
    /// so; `day`, `nil` and a word this build does not know keep the day band.
    static func bandTemplate(basis: String?) -> String {
        basis == "sameHours"
            ? String(localized: "clinicalSignals.healthStatus.band.sameHours")
            : String(localized: "clinicalSignals.healthStatus.band")
    }
}
