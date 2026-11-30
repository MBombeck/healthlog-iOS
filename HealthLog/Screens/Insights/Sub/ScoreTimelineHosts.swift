import SwiftUI

/// **The score page "Verlauf" of one score**, inside the score's sheet when
/// the server has `insights.score-detail-v2` (readiness, the sleep score,
/// the health score, stress and strain).
///
/// It reads the score's page once without a day (the newest scored day,
/// whose `days` give the bars), then the picked day's page whenever the day
/// changes (`day` on the single derived route). The newest page stays as the
/// frame, so the bars and the picker stand while another day loads.
struct ScoreTimelineHost<Notes: View, MethodExtras: View>: View {
    let metric: String
    let title: String
    var sourcesTopic: MedicalSourceTopic
    var canOpenMood = true
    /// A health score pillar's own band, from the pillar report.
    var partBands: [String: String] = [:]
    var onSelect: ((ScoreDetailModel.Target) -> Void)?
    @ViewBuilder var notes: Notes
    @ViewBuilder var methodExtras: MethodExtras

    @Environment(DerivedInsightsStore.self) private var derivedStore: DerivedInsightsStore?
    @State private var frame: ScoreDetail?
    @State private var pickedDay: String?
    @State private var answers: [String: ScoreTimelineModel.DayAnswer] = [:]
    @State private var window: ScoreTimelineModel.Window = .month

    private var day: String {
        ScoreTimelineHostLogic.day(picked: pickedDay, frame: frame, fallback: BerlinDayKey.string())
    }

    private var model: ScoreTimelineModel {
        .page(
            metric: metric,
            title: title,
            selectedDay: day,
            answer: answers[day] ?? .loading,
            frame: frame,
            fallbackToday: BerlinDayKey.string(),
            partBands: partBands,
            canOpenMood: canOpenMood
        )
    }

    var body: some View {
        ScoreTimelinePage(
            model: model,
            sourcesTopic: sourcesTopic,
            window: $window,
            onPick: { pickedDay = $0 },
            onSelect: onSelect,
            notes: { notes },
            methodExtras: { methodExtras }
        )
        .task(id: metric) {
            guard frame == nil else { return }
            let newest = await derivedStore?.fetchDetail(metric: metric, day: nil)
            frame = newest
            answers[newest?.day ?? day] = ScoreTimelineHostLogic.answer(newest)
        }
        .task(id: day) {
            guard frame != nil, answers[day] == nil else { return }
            let requested = day
            answers[requested] = await ScoreTimelineHostLogic.answer(derivedStore?.fetchDetail(metric: metric, day: requested))
        }
    }
}

extension ScoreTimelineHost where Notes == EmptyView, MethodExtras == EmptyView {
    init(
        metric: String,
        title: String,
        sourcesTopic: MedicalSourceTopic,
        canOpenMood: Bool = true,
        onSelect: ((ScoreDetailModel.Target) -> Void)? = nil
    ) {
        self.init(
            metric: metric,
            title: title,
            sourcesTopic: sourcesTopic,
            canOpenMood: canOpenMood,
            onSelect: onSelect,
            notes: { EmptyView() },
            methodExtras: { EmptyView() }
        )
    }
}

/// The pure decisions of the host.
enum ScoreTimelineHostLogic {
    /// The day on screen: the one picked, else the day of the newest page,
    /// else today.
    nonisolated static func day(picked: String?, frame: ScoreDetail?, fallback: String) -> String {
        picked ?? frame?.day ?? fallback
    }

    /// The server's page for a day as the page shows it: no page (a failed
    /// read, a day outside the window) has no parts.
    nonisolated static func answer(_ detail: ScoreDetail?) -> ScoreTimelineModel.DayAnswer {
        detail.map(ScoreTimelineModel.DayAnswer.loaded) ?? .missing
    }
}
