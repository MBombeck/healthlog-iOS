import SwiftUI

/// **The detail of a derived score** (Readiness, sleep score, recovery,
/// strain, stress), a sheet from its tile on the Insights overview.
///
/// It only fetches and routes: the page itself is ``ScoreDetailPage``, the
/// one detail every score shares. The batch the overview reads carries no
/// assessment, so the sheet reads the single route on open and hands the text
/// to the model.
struct WellnessScoreDetailSheet: View {
    let dto: DerivedMetricDTO
    /// Deep-nav into a contributor's metric page. The sheet dismisses first,
    /// then the parent pushes the metric screen.
    let onSelectMetric: ((MetricKind) -> Void)?
    /// Deep-nav from the mood contributor into the Mood page, which is not a
    /// chartable `MetricKind` and needs its own seam.
    var onSelectMood: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(DerivedInsightsStore.self) private var derivedStore

    /// The assessment the single route answered; until then whatever the
    /// handed DTO carried.
    @State private var loadedAssessment: DerivedMetricDTO.Assessment?
    @State private var pageHeight: CGFloat?
    /// The server's feature keys, watched for this key alone
    /// (``ObservedDefaultsString``).
    private var featureKeys: String? {
        ServerFeatureKeys.observed.value
    }

    /// The morning read, where Home loaded it: the night in words and a
    /// device's own value stand on this page, not under the ring on Home.
    @Environment(DailyDigestStore.self) private var digestStore: DailyDigestStore?

    private var model: ScoreDetailModel {
        ScoreDetailModel.derived(
            dto,
            assessment: loadedAssessment ?? dto.assessment,
            canOpenMood: onSelectMood != nil,
            contract: ServerFeatureKeys.isOpen(.scoreOrigin, in: featureKeys)
        )
        .adding(ScoreDetailModel.morningDetails(metric: dto.metric, morning: digestStore?.morning))
    }

    /// The page "Verlauf" (concept C) for readiness, the sleep score, stress
    /// and strain on a server with `insights.score-detail-v2`; recovery and
    /// every server without the key keep the page they had.
    private var showsTimeline: Bool {
        ScoreTimelineModel.serves(dto.metric, contract: ServerFeatureKeys.isOpen(.scoreDetailV2, in: featureKeys))
    }

    var body: some View {
        HLSheetScaffold(verbatim: InsightsDerivedCopy.title(for: dto.metric), size: showsTimeline ? .wide(height: pageHeight) : .standard) {
            if showsTimeline {
                ScoreTimelineHost(
                    metric: dto.metric,
                    title: InsightsDerivedCopy.title(for: dto.metric),
                    sourcesTopic: .derivedScore(dto.metric),
                    canOpenMood: onSelectMood != nil,
                    onSelect: open
                )
                .hlPageSheetHeight($pageHeight)
            } else {
                ScoreDetailPage(model: model, sourcesTopic: .derivedScore(dto.metric), onSelect: open)
            }
        }
        .task(id: dto.metric) {
            // The page "Verlauf" shows no assessment.
            guard !showsTimeline, WellnessScorePresentation.Archetype.isAssessable(dto.metric),
                  let fresh = await derivedStore.fetchSingle(metric: dto.metric),
                  let assessment = fresh.assessment else { return }
            loadedAssessment = assessment
        }
    }

    private func open(_ target: ScoreDetailModel.Target) {
        switch target {
        case .mood:
            guard let onSelectMood else { return }
            dismiss()
            onSelectMood()
        case let .metric(kind):
            guard let onSelectMetric else { return }
            dismiss()
            onSelectMetric(kind)
        }
    }
}
