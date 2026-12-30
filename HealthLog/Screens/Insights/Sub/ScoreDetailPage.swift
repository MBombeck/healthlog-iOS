import SwiftUI

/// **The one detail page of every score.**
///
/// Built after the sleep score's detail, which is the reference: the
/// explanation as flowing text, then "Was zählt hier rein" with one row per
/// value that counts (ring, name, weight, value), then the score's course
/// over its window, then what the score is.
/// Readiness, the health score, recovery, strain and stress hand in a
/// ``ScoreDetailModel`` and get exactly this page; none of them lays out a
/// detail of its own (`ScoreDetailBuildingBlockTests`).
///
/// A score without parts shows a sentence in the rows' place, in the same
/// card under the same heading. The course stands after the rows for every
/// score, drawn by the one chart (``HLSparkline``): the overview's tile
/// shows none. `extras` holds what only one score has (the health score's
/// confidence and settings); it stands after the course and before the
/// explainer, and is empty for every other score.
struct ScoreDetailPage<Extras: View>: View {
    let model: ScoreDetailModel
    var sourcesTopic: MedicalSourceTopic
    /// A tap on a row that leads somewhere. `nil` draws every row plain.
    var onSelect: ((ScoreDetailModel.Target) -> Void)?
    @ViewBuilder var extras: Extras

    var body: some View {
        HLPage {
            head
            ForEach(model.sections, id: \.self) { section in
                switch section {
                case .explanation: explanation
                case .contributors: contributors
                case .breakdownNote: breakdownNote
                case .course: course
                case .whatIs:
                    extras
                    whatIs
                }
            }
        }
        .navigationTitle(Text(verbatim: model.title))
        .navigationBarTitleDisplayMode(.inline)
        // The citation pushes inside the surrounding stack.
        .hlSheetStack()
        .accessibilityIdentifier("insights.scoreSheet.\(model.id)")
    }

    // MARK: - The ring

    /// The score's ring in the card at the head, the ring of the page
    /// "Verlauf" at the same size, with whose number it is beside it.
    @ViewBuilder
    private var head: some View {
        if let ring = model.ring {
            HLCard {
                HLAdaptiveStack(alignment: .center, spacing: HLSpace.md) { stacked in
                    HLScoreRingLockup(
                        fraction: ring.fraction,
                        value: ring.value,
                        tone: ring.tone,
                        isLoad: ring.isLoad,
                        diameter: HLScoreRingLockup.pageDiameter,
                        accessibilityLabel: ring.statement,
                        accessibilityDetail: ring.spokenDetail
                    )
                    if let origin = model.origin.label {
                        Text(verbatim: origin)
                            .hlText(.rowTitle)
                            .accessibilityIdentifier("insights.scoreSheet.origin")
                    }
                    if !stacked { Spacer(minLength: 0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("insights.scoreSheet.ring")
        }
    }

    // MARK: - Explanation

    /// The server's words about the number, as grey flowing text without a
    /// card, directly under the title.
    private var explanation: some View {
        VStack(alignment: .leading, spacing: HLSpace.sm) {
            if model.ring == nil, let origin = model.origin.label {
                Text(verbatim: origin)
                    .hlText(.footnote)
                    .accessibilityIdentifier("insights.scoreSheet.origin")
            }
            ForEach(model.explanation, id: \.self) { paragraph in
                HLInsightProse(text: paragraph)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("insights.scoreSheet.assessment")
    }

    // MARK: - What counts

    private var contributors: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            HLSectionHeader(verbatim: model.contributorsHeading, rank: .area)
            // One card of rows, not a card per value.
            HLCard(layout: .rows) {
                ForEach(model.rows) { row in
                    ScoreDetailRow(row: row, onSelect: onSelect)
                }
            }
            footnotes
        }
        .hlContainerGap(HLLayout.cardGap)
    }

    /// The sentence that stands where the rows would: same heading, same card.
    private var breakdownNote: some View {
        VStack(alignment: .leading, spacing: HLLayout.cardGap) {
            HLSectionHeader(verbatim: model.contributorsHeading, rank: .area)
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.sm) {
                    ForEach(model.breakdownNote, id: \.self) { line in
                        Text(verbatim: line)
                            .hlText(.factLabel)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("insights.scoreSheet.breakdownNote")
            footnotes
        }
        .hlContainerGap(HLLayout.cardGap)
    }

    private var footnotes: some View {
        ForEach(model.footnotes, id: \.self) { note in
            Text(verbatim: note)
                .hlText(.rowSubtitle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - The course

    /// The course line's height on the page.
    nonisolated static var courseHeight: CGFloat {
        HLChartStyle.height(.course)
    }

    /// The score's course over its window with the window named under it,
    /// the same card in the same place for every score.
    @ViewBuilder
    private var course: some View {
        if let course = model.course {
            HLCard {
                VStack(alignment: .leading, spacing: HLSpace.xs) {
                    HLSparkline(values: course.series, minimumSpan: 100)
                        .frame(height: Self.courseHeight)
                    Text(verbatim: course.caption)
                        .hlText(.footnote)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("insights.scoreSheet.course")
        }
    }

    // MARK: - What the score is

    private var whatIs: some View {
        // The title is already localized; as a key it finds no entry and
        // stands as it is.
        HLCard(LocalizedStringKey(model.whatIsTitle), style: .outline) {
            VStack(alignment: .leading, spacing: HLSpace.sm) {
                if let whatIs = model.whatIs {
                    Text(verbatim: whatIs)
                        .hlText(.factLabel)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let caveat = model.caveat {
                    Text(verbatim: caveat)
                        .hlText(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The literature behind the score, one tap from the claim.
                HLSourcesLink(topic: sourcesTopic)
            }
        }
    }
}

extension ScoreDetailPage where Extras == EmptyView {
    init(
        model: ScoreDetailModel,
        sourcesTopic: MedicalSourceTopic,
        onSelect: ((ScoreDetailModel.Target) -> Void)? = nil
    ) {
        self.init(model: model, sourcesTopic: sourcesTopic, onSelect: onSelect) { EmptyView() }
    }
}

// MARK: - One row

/// One value that counts: the ring in the symbol column, name and weight (or
/// the reason the value is withheld), the value on the right. A row that
/// leads somewhere opens its page as a whole, without a chevron.
private struct ScoreDetailRow: View {
    let row: ScoreDetailModel.Row
    let onSelect: ((ScoreDetailModel.Target) -> Void)?

    var body: some View {
        let content = HLRow(
            title: Text(verbatim: row.label),
            detail: row.detail.map { Text(verbatim: $0) },
            // The number in the band of its ring, as on the page "Verlauf".
            value: row.valueText.map { Text(verbatim: $0).hlScoreBand(row.fraction == nil ? nil : row.tone.band) }
        ) {
            // The ring's tone is the row's: the band of a health score pillar
            // where the server sent one, neutral for every other part; a part
            // without a value is empty. The band's word is spoken only.
            HLScoreRing(fraction: row.fraction ?? 0, tone: row.fraction == nil ? .empty : row.tone, compact: true)
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
        }
        if let target = row.target, let onSelect {
            HLRowButton { onSelect(target) } label: { content }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: accessibilityLabel))
                .accessibilityHint(Text("Double-tap to open detail view"))
                .accessibilityIdentifier("insights.scoreSheet.contributor.\(row.id)")
        } else {
            content
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text(verbatim: accessibilityLabel))
                .accessibilityIdentifier("insights.scoreSheet.contributor.\(row.id)")
        }
    }

    private var accessibilityLabel: String {
        row.spokenLabel
    }
}

// MARK: - The one sheet a score tile opens

/// The detail a tapped score tile opens, whichever score it is. Both tile
/// hosts of the overview present this and nothing else.
struct InsightsScoreDetailRoute: View {
    let detail: InsightsScoreCardDetail
    let onSelectMetric: ((MetricKind) -> Void)?
    var onSelectMood: (() -> Void)?

    var body: some View {
        switch detail {
        case let .derived(dto):
            WellnessScoreDetailSheet(dto: dto, onSelectMetric: onSelectMetric, onSelectMood: onSelectMood)
        case .healthScore:
            InsightsHealthScoreSheet(onSelectMetric: onSelectMetric)
        }
    }
}
