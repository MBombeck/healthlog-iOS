import SwiftUI

/// **The health score's detail**, a sheet from its tile on the Insights
/// overview, the same way every other score opens its detail.
///
/// The page is ``ScoreDetailPage``, the one detail every score shares: the
/// server's lines about the number as the explanation, the pillars that
/// carried it as the rows, its course, then what the score is. What only
/// this score has (how well it is covered, the way to its settings, the
/// retry of a failed pillar read) stands in the page's extras.
///
/// Every value is the server's (`HealthScoreStore`); nothing is computed
/// here. Without the pillar report (a 1.49 server, a failed read) the rows
/// show the pillars without values, as before.
struct InsightsHealthScoreSheet: View {
    /// Deep-nav into a pillar's metric page on the page "Verlauf"; the sheet
    /// dismisses first.
    var onSelectMetric: ((MetricKind) -> Void)?

    @Environment(HealthScoreStore.self) private var store
    /// Optional: a host without the gate shows no rest-mode line.
    @Environment(ModuleGate.self) private var moduleGate: ModuleGate?
    @Environment(\.dismiss) private var dismiss
    @State private var pageHeight: CGFloat?

    /// The page "Verlauf" (concept C) on a server with `insights.score-detail-v2`.
    private var showsTimeline: Bool {
        ScoreTimelineModel.serves("HEALTH_SCORE", contract: ServerFeatureKeys.isOpen(.scoreDetailV2, in: ServerFeatureKeys.observed.value))
    }

    var body: some View {
        HLSheetScaffold("Health score", size: showsTimeline ? .wide(height: pageHeight) : .standard) {
            if let score = store.score, showsTimeline {
                ScoreTimelineHost(
                    metric: "HEALTH_SCORE",
                    title: String(localized: "Health score"),
                    sourcesTopic: .healthScore,
                    partBands: InsightsHealthScoreContent.pillarBands(store.pillarReport),
                    onSelect: open
                ) {
                    // The failed read stands by the pillars; the withheld
                    // pillar comes with the day's page (`withheld`), the
                    // coverage and the choice of pillars stand in "Berechnung".
                    InsightsHealthScoreExtras(
                        score: score,
                        report: store.pillarReport,
                        reportError: store.pillarError,
                        showsMethod: false,
                        showsWithheld: false
                    ) {
                        Task { await store.loadPillars(force: true) }
                    }
                } methodExtras: {
                    InsightsHealthScoreSettingsLink()
                }
                .hlPageSheetHeight($pageHeight)
            } else if let score = store.score {
                ScoreDetailPage(
                    model: .health(
                        score,
                        report: store.pillarReport,
                        restModeLine: restModeLine(score),
                        history: store.history
                    ),
                    sourcesTopic: .healthScore
                ) {
                    InsightsHealthScoreExtras(
                        score: score,
                        report: store.pillarReport,
                        reportError: store.pillarError
                    ) {
                        Task { await store.loadPillars(force: true) }
                    }
                }
            }
        }
        .task {
            await store.loadPillars()
            await store.loadHistory()
        }
    }

    private func open(_ target: ScoreDetailModel.Target) {
        guard case let .metric(kind) = target, let onSelectMetric else { return }
        dismiss()
        onSelectMetric(kind)
    }

    /// The rest-mode line, only while the server flags a rest phase and the
    /// illness module is on (the gate of `RestModeGate`).
    private func restModeLine(_ score: HealthScore) -> String? {
        guard let restMode = score.activeRestMode, moduleGate?.isEnabled(.illness) == true else { return nil }
        return HealthScorePresentation.restModeLine(for: restMode)
    }
}

/// What only the health score's detail has, in the shared page's extras:
/// the failed pillar read with its retry, the pillar withheld for safety
/// signposting with the way to help, the coverage and the way to the
/// settings. The course is the page's own part, as for every score.
struct InsightsHealthScoreExtras: View {
    let score: HealthScore
    var report: HealthScorePillarReport?
    var reportError: HLError?
    /// `false` on the page "Verlauf", where the coverage and the way to the
    /// settings stand in "Berechnung".
    var showsMethod = true
    /// `false` on the page "Verlauf", which shows the withheld pillar from
    /// the day's page (`detail.withheld`).
    var showsWithheld = true
    var onRetry: (() -> Void)?

    var body: some View {
        pillars
        if showsWithheld, InsightsHealthScoreContent.withheldLine(report) != nil {
            InsightsHealthScoreWithheldRow()
        }
        if showsMethod {
            method
        }
    }

    @ViewBuilder
    private var method: some View {
        if let confidence = score.confidence {
            HLCard {
                // The band names itself ("High confidence"); the server's
                // coverage stands beside it.
                HLFactRow(
                    label: Text(verbatim: HealthScorePresentation.label(for: confidence.band)),
                    value: Text(verbatim: HLNumberFormat.percent(confidence.score))
                )
            }
        }
        InsightsHealthScoreSettingsLink()
    }
}

/// The way to what counts, as the web panel links its settings.
struct InsightsHealthScoreSettingsLink: View {
    var body: some View {
        HLCard(layout: .rows) {
            HLSettingsActionRow(
                icon: "slider.horizontal.3",
                title: "Health Score",
                subtitle: "Which pillars count",
                presents: .push
            ) {
                SettingsHealthScoreScreen()
            }
            .accessibilityIdentifier("insights.healthScoreSheet.settings")
        }
    }
}

extension InsightsHealthScoreExtras {
    /// What belongs to the pillar rows above: the read that failed, with the
    /// one retry on the surface beside the failure it mends.
    private var pillars: some View {
        ErrorBanner(error: InsightsHealthScoreContent.failure(report, error: reportError), retry: onRetry)
    }
}

/// A pillar the server withheld for safety signposting (PHQ-9 item 9): one
/// sentence and the way to the Mental wellbeing area, where the check-in's
/// result and its support stand (web `HealthScoreWithheldLine`,
/// HealthLog#1606). The ring says nothing about it. The push needs no module
/// and no router, so the way to help is there whenever the sentence is.
struct InsightsHealthScoreWithheldRow: View {
    var body: some View {
        HLCard(layout: .rows) {
            HLSettingsActionRow(
                icon: "brain.head.profile",
                title: "insights.healthScore.crisisSupportLink",
                subtitle: "insights.healthScore.crisisWithheld",
                presents: .push
            ) {
                MentalWellbeingScreen()
            }
            .accessibilityIdentifier("insights.healthScoreSheet.crisisSupport")
        }
    }
}

/// The pure readings of the health score's detail: which line compares the
/// week, what a pillar is called and worth, which failure the page names.
enum InsightsHealthScoreContent {
    /// Whether the pillar row says "set the colour of this score". Only on a
    /// payload without ``HealthScore/bandSetterLine``: where the server's
    /// line stands under the ring, the ring follows the number (#203,
    /// HealthLog#1575) and the sentence would no longer be true.
    nonisolated static func namesColourSetter(_ pillar: HealthScorePillar, in score: HealthScore) -> Bool {
        pillar == score.bandSetter && score.bandSetterLine == nil
    }

    /// The line under a pillar's name: its share of the score as the server
    /// published it ("Gewichtung: 25 %", the wording of every other score's
    /// rows), then "bestimmt die Farbe" where no server line says so. `nil`
    /// without either; a pillar without a weight shows none.
    nonisolated static func pillarDetail(
        _ pillar: HealthScorePillar,
        in score: HealthScore,
        report: HealthScorePillarReport?
    ) -> String? {
        let weight = report?.pillars.first { $0.id == pillar }?.weight.map { share in
            String(localized: "Weight · \(HLNumberFormat.percent(Int((share * 100).rounded())))")
        }
        let setter = namesColourSetter(pillar, in: score) ? String(localized: "insights.healthScore.setsColour") : nil
        let lines = [weight, setter].compactMap(\.self)
        return lines.isEmpty ? nil : lines.joined(separator: ", ")
    }

    /// "+3 vs. last week", or the short reason there is no comparison.
    nonisolated static func comparisonLine(_ score: HealthScore) -> String? {
        if let delta = score.delta {
            let number = HLValueFormat.signedNumber(Double(delta), fractionDigits: 0 ... 0)
            return String(localized: "insights.healthScore.delta \(number)")
        }
        return score.deltaReason.map(HealthScorePresentation.shortLabel(for:))
    }

    /// The Tension Verdict (web `insights.healthScore.tension`): which
    /// readiness signals support the day and which strain it. Only with a
    /// disagreement on both sides; the names are the readiness contributors'.
    nonisolated static func tensionLine(_ tension: HealthScoreTension?) -> String? {
        guard let tension, tension.isShown else { return nil }
        /// The snapshot sends keys alone; one the app cannot name is left out,
        /// and with a side empty the sentence has nothing to say.
        func names(_ keys: [String]) -> String {
            keys.compactMap { WellnessScorePresentation.Contributor.name($0, label: nil) }.joined(separator: ", ")
        }
        let positive = names(tension.positive), negative = names(tension.negative)
        guard !positive.isEmpty, !negative.isEmpty else { return nil }
        return String(localized: "insights.healthScore.tension \(positive) \(negative)")
    }

    /// The server's name of a pillar where the snapshot sent one (#203),
    /// else the app's own.
    nonisolated static func pillarTitle(_ pillar: HealthScorePillar, in report: HealthScorePillarReport?) -> String {
        report?.pillars.first { $0.id == pillar }?.displayName ?? HealthScorePresentation.label(for: pillar)
    }

    /// Each scored pillar's own band as the server sent it, by pillar id,
    /// for the page "Verlauf".
    nonisolated static func pillarBands(_ report: HealthScorePillarReport?) -> [String: String] {
        var bands: [String: String] = [:]
        for pillar in report?.pillars ?? [] where pillar.score != nil {
            if let band = pillar.band { bands[pillar.id.rawValue] = band }
        }
        return bands
    }

    /// The server's score of one pillar ("84"), or `nil` without a report or
    /// for a pillar that did not score.
    nonisolated static func pillarValue(_ pillar: HealthScorePillar, in report: HealthScorePillarReport?) -> String? {
        guard let score = report?.pillars.first(where: { $0.id == pillar })?.score else { return nil }
        return String(Int(score.rounded()))
    }

    /// The failure under the pillars: the pillars the server could not read
    /// (named, web `read_failed`), else the failed read of the report itself.
    nonisolated static func failure(_ report: HealthScorePillarReport?, error: HLError?) -> HLError? {
        guard let line = readFailedLine(report) else { return error }
        return .server(status: 200, code: "health_score_pillar_read_failed", message: line)
    }

    /// "Wohlbefinden zählt nach deinem letzten Check-in nicht mit." when the
    /// server withheld a pillar for safety signposting (web
    /// `insights.healthScore.crisisWithheld`), `nil` otherwise. Only the
    /// wellbeing pillar is ever withheld this way; the gate is the server's.
    nonisolated static func withheldLine(_ report: HealthScorePillarReport?) -> String? {
        guard let report, !report.safetyRows.isEmpty else { return nil }
        return String(localized: "insights.healthScore.crisisWithheld")
    }

    /// "Blutdruck: Daten konnten nicht geladen werden" for the pillars whose
    /// read failed on the server (web `read_failed`), `nil` when none did.
    nonisolated static func readFailedLine(_ report: HealthScorePillarReport?) -> String? {
        let failed = report?.pillars.filter { $0.reason == "read_failed" } ?? []
        guard !failed.isEmpty else { return nil }
        let names = failed.map(\.displayName).joined(separator: ", ")
        let line = failed.compactMap(\.reasonText).first ?? String(localized: "insights.healthScore.reason.readFailed")
        return "\(names): \(line)"
    }

    /// The notes under the pillars: a pillar set that changed, a selection
    /// the person made, a score without a measured pillar.
    nonisolated static func pillarNotes(_ score: HealthScore) -> [String] {
        var notes: [String] = []
        if let notice = score.compositionNotice {
            notes += HealthScorePresentation.noticeLines(notice)
        }
        if score.runsOnChosenComposition {
            notes.append(HealthScorePresentation.chosenCompositionExplanation)
        }
        if let basis = score.scoreBasis, !basis.physiological {
            notes.append(HealthScorePresentation.basisWithoutPhysiology)
        }
        return notes
    }
}
