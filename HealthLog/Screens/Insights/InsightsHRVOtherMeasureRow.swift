import SwiftUI

/// The SDNN row on an RMSSD page (#2013).
///
/// With readings of both measures the HRV page shows RMSSD (``HRVMeasureRule``)
/// and SDNN keeps a chart of its own: this row opens the SDNN page, titled
/// with its measure, pushed outside the pager. The two are never one line.
/// Un-mounts on every other page and on an account without SDNN, so it is
/// never a dead tap.
///
/// A view of its own so only the row, not the whole metric page, follows the
/// recovery family.
struct InsightsHRVOtherMeasureRow: View {
    /// The measure the page shows.
    let shownKind: MetricKind

    @Environment(RecoveryInsightsStore.self) private var recoveryStore

    var body: some View {
        if let other = recoveryStore.otherHRVMeasure(besides: shownKind) {
            HLCard(layout: .rows) {
                HLSettingsActionRow(
                    icon: other.descriptor.sfSymbol,
                    title: "measurements.typeHeartRateVariability",
                    subtitle: "insights.hrv.otherMeasure.subtitle",
                    presents: .push
                ) {
                    InsightsHRVOtherMeasurePage(kind: other)
                }
                .accessibilityIdentifier("insights.metric.hrv.otherMeasure")
            }
        }
    }
}

/// The SDNN page the row opens, built only when pushed. It has the bar for
/// the way back and no strip, and leaves the assessment out: the server writes
/// the one HRV assessment about RMSSD on such an account.
private struct InsightsHRVOtherMeasurePage: View {
    let kind: MetricKind

    @Environment(\.appContainer) private var appContainer

    var body: some View {
        if let appContainer {
            InsightsMetricScreen(
                kind: kind,
                readsAssessment: false,
                store: appContainer.makeChartDetailStore(kind: kind)
            )
            .toolbar(.visible, for: .navigationBar)
            .environment(\.insightsInPager, false)
        }
    }
}
